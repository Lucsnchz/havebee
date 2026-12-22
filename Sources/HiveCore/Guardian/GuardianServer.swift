import CGuardian
import Foundation

/// El guardián: abre los programas en sus terminales, guarda lo último que salió y se lo pasa a Havebee. Si Havebee
/// se va, sigue leyendo; cuando vuelve, le da la terminal como estaba.
///
/// Todo pasa en `queue`, de a una cosa por vez.
public final class GuardianServer: @unchecked Sendable {
    public struct Limits: Sendable {
        /// Cuánto se guarda de cada terminal.
        public var log = 4 << 20
        /// Con Havebee así de atrasada se deja de leer: el programa espera, como si le hablara directo.
        public var lag = 1 << 20
        /// Cuánto sigue abierto sin nada que cuidar.
        public var idle: TimeInterval = 60
        /// Cuánto se espera a que Havebee vuelva antes de avisar que lo que corre quedó solo.
        public var alone: TimeInterval = 5
        /// Cada cuánto se vuelve a avisar, por si el ícono ya no está.
        public var reminder: TimeInterval = 60
        /// Cuánto se espera lo último de un programa que terminó, si algo que dejó corriendo tiene la terminal abierta.
        public var drain: TimeInterval = 0.5

        public init() {}
    }

    private let queue = DispatchQueue(label: "havebee.guardian")
    private let listener: Int32
    private let trust: GuardianTrust
    private let limits: Limits
    /// Ya no queda nada que cuidar.
    private let onIdle: @Sendable () -> Void
    /// Quedó algo corriendo y Havebee no está.
    private let onAlone: @Sendable () -> Void

    private var accepting: DispatchSourceRead?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var sessions: [UUID: Session] = [:]
    private var idleSince = 0
    private var aloneSince = 0
    private var closing = false
    private let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 << 10, alignment: 16)

    public init(listener: Int32, trust: GuardianTrust, limits: Limits = Limits(), onAlone: @escaping @Sendable () -> Void = {},
                onIdle: @escaping @Sendable () -> Void) {
        self.listener = listener
        self.trust = trust
        self.limits = limits
        self.onIdle = onIdle
        self.onAlone = onAlone
    }

    deinit { scratch.deallocate() }

    public func start() {
        queue.async { [self] in
            _ = fcntl(listener, F_SETFL, O_NONBLOCK)
            _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
            let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
            source.setEventHandler { [weak self] in self?.accept() }
            let listener = listener
            source.setCancelHandler { close(listener) }
            source.activate()
            accepting = source
            checkIdle()
        }
    }

    /// Cierra todo lo que corre, dejándolo guardar, y avisa cuando terminó (o cuando se acabó el tiempo).
    public func finishAll(within grace: TimeInterval, then done: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            closing = true
            for session in sessions.values { finish(session, GuardianFinish(grace: grace, letsItSave: true)) }
            waitUntilNothingRuns(until: .now() + grace + 1, done)
        }
    }

    private func waitUntilNothingRuns(until deadline: DispatchTime, _ done: @escaping @Sendable () -> Void) {
        guard sessions.values.contains(where: { !$0.exited }), DispatchTime.now() < deadline else { return done() }
        queue.asyncAfter(deadline: .now() + 0.05) { [self] in waitUntilNothingRuns(until: deadline, done) }
    }

    /// Deja de escuchar y corta las conexiones (para las pruebas). Los programas siguen.
    public func stop() {
        queue.sync {
            accepting?.cancel()
            accepting = nil
            for client in clients.values { drop(client) }
            for session in sessions.values {
                session.reading?.cancel()
                session.watching?.cancel()
                if session.master >= 0, session.reading == nil { close(session.master) }
            }
            sessions = [:]
        }
    }

    // MARK: - Conexiones

    // Los dos se tocan solo en `queue`.
    private final class Client: @unchecked Sendable {
        let fd: Int32
        /// Quién era al conectarse, y lo que tiene que devolver para que se le haga caso.
        let identity: Data
        let challenge = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        var isProven = false
        var inbox = GuardianInbox()
        var reading: DispatchSourceRead?
        var writing: DispatchSourceWrite?
        var isWaitingToWrite = false
        var isGone = false
        /// Lo que falta mandar del último mensaje.
        var outbox = Data()
        var prologue: [UInt8] = []

        var session: Session?
        /// Por dónde va de la salida, y hasta dónde llega lo que ya estaba cuando se conectó.
        var offset = 0
        var liveFrom = 0
        /// El último tamaño que se le dijo, por su lugar.
        var sizedAt = -1
        var toldPreamble = false
        var toldLive = false
        var toldEnding = false

        init(fd: Int32, identity: Data) {
            self.fd = fd
            self.identity = identity
        }
    }

    private final class Session: @unchecked Sendable {
        let id: UUID
        let pid: pid_t
        let directory: String
        var master: Int32
        var note: Data?
        var log: OutputLog
        var reading: DispatchSourceRead?
        var isPaused = false
        var watching: DispatchSourceProcess?
        /// macOS ya dijo cómo terminó; puede faltar leer lo último que escribió.
        var exited = false
        var code: Int32?
        var ending: GuardianEnding?
        /// La cortaron y nadie la espera: existe solo hasta que termine de cerrarse.
        var isForgotten = false
        weak var client: Client?

        init(id: UUID, pid: pid_t, directory: String, master: Int32, note: Data?, log: OutputLog) {
            self.id = id
            self.pid = pid
            self.directory = directory
            self.master = master
            self.note = note
            self.log = log
        }

        var summary: GuardianSession {
            GuardianSession(id: id, pid: pid, directory: directory, note: note, ending: ending, isClosing: isForgotten ? true : nil)
        }
    }

    private func accept() {
        while true {
            let fd = Darwin.accept(listener, nil, nil)
            guard fd >= 0 else {
                if errno == EINTR || errno == ECONNABORTED { continue }
                return
            }
            GuardianSocket.prepare(fd)
            guard !closing, let identity = trust.identity(of: fd) else {
                close(fd)
                continue
            }
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            let client = Client(fd: fd, identity: identity)
            clients[ObjectIdentifier(client)] = client
            // El archivo se cierra cuando ninguno de los dos lo usa.
            let reading = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            let writing = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
            let users = DispatchGroup()
            users.enter()
            users.enter()
            reading.setCancelHandler { users.leave() }
            writing.setCancelHandler { users.leave() }
            users.notify(queue: queue) { close(fd) }
            reading.setEventHandler { [weak self, weak client] in
                guard let self, let client else { return }
                self.receive(from: client)
            }
            writing.setEventHandler { [weak self, weak client] in
                guard let self, let client else { return }
                self.stopWaiting(client)
                self.pump(client)
            }
            client.reading = reading
            client.writing = writing
            client.outbox = GuardianMessage.challenge.framed(client.challenge)
            reading.activate()
            pump(client)
        }
    }

    private func drop(_ client: Client) {
        guard clients.removeValue(forKey: ObjectIdentifier(client)) != nil else { return }
        client.reading?.cancel()
        // Una fuente frenada no se puede soltar.
        if !client.isWaitingToWrite { client.writing?.resume() }
        client.isWaitingToWrite = true
        client.writing?.cancel()
        if let session = client.session, session.client === client {
            session.client = nil
            resume(session)
            checkAlone()
        }
        client.session = nil
        checkIdle()
    }

    private func receive(from client: Client) {
        while clients[ObjectIdentifier(client)] != nil {
            let count = read(client.fd, scratch.baseAddress!, scratch.count)
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN { return }
            guard count > 0 else { return drop(client) }
            client.inbox.add(UnsafeRawBufferPointer(rebasing: scratch[0..<count]))
            do {
                while let message = try client.inbox.next() {
                    handle(message.kind, message.payload, from: client)
                    guard clients[ObjectIdentifier(client)] != nil else { return }
                }
            } catch {
                return drop(client)
            }
        }
    }

    /// Si el pedido que se acaba de leer es de quien se comprobó al conectarse. Otro programa podría conectarse, dejar el
    /// pedido escrito y recién ahí convertirse en Havebee, o usar el mismo socket desde otro proceso. Havebee, después de
    /// pedir, espera callada: si hay algo más, o ya se fue, no se abre nada.
    private func isStillThere(_ client: Client) -> Bool {
        guard client.inbox.isEmpty, trust.identity(of: client.fd) == client.identity else { return false }
        var byte: UInt8 = 0
        return recv(client.fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) < 0 && errno == EAGAIN
    }

    private func handle(_ kind: GuardianMessage?, _ payload: ArraySlice<UInt8>, from client: Client) {
        guard client.isProven else {
            guard kind == .proof, Data(payload) == client.challenge else { return drop(client) }
            client.isProven = true
            return
        }
        switch kind {
        case .prologue:
            guard client.session == nil else { return }
            client.prologue += payload
        case .request:
            guard isStillThere(client) else { return drop(client) }
            guard client.session == nil, let request = GuardianMessage.decode(GuardianRequest.self, from: payload) else {
                return answer(client, GuardianWelcome(failure: EPROTO))
            }
            answer(request, client)
        case .resize:
            guard let session = client.session, let size = GuardianMessage.decode(TerminalSize.self, from: payload) else { return }
            resize(session, size)
        case .note:
            client.session?.note = Data(payload)
        case .finish:
            guard let session = client.session, let how = GuardianMessage.decode(GuardianFinish.self, from: payload) else { return }
            if how.forgets == true { session.isForgotten = true }
            finish(session, how)
            if session.isForgotten, session.ending != nil { sessions[session.id] = nil }
        case .forget:
            guard let session = client.session, session.ending != nil else { return }
            sessions[session.id] = nil
            drop(client)
        case .proof, .challenge, .welcome, .output, .resized, .live, .ended, nil:
            break
        }
    }

    private func answer(_ request: GuardianRequest, _ client: Client) {
        switch request.action {
        case .list:
            answer(client, GuardianWelcome(sessions: sessions.values.map(\.summary)))
        case .start:
            guard let id = request.id, let program = request.program, sessions[id] == nil else {
                return answer(client, GuardianWelcome(failure: EINVAL))
            }
            do {
                let session = try open(program, id: id, size: request.size ?? TerminalSize(columns: 80, rows: 24),
                                       note: request.note, prologue: client.prologue)
                client.prologue = []
                attach(client, to: session, from: session.log.end)
            } catch {
                answer(client, GuardianWelcome(failure: (error as? POSIXError)?.code.rawValue ?? EIO))
            }
        case .attach:
            guard let session = request.id.flatMap({ sessions[$0] }), !session.isForgotten else {
                return answer(client, GuardianWelcome(failure: ESRCH))
            }
            attach(client, to: session, from: session.log.start)
        }
    }

    private func answer(_ client: Client, _ welcome: GuardianWelcome) {
        client.outbox.append(GuardianMessage.welcome.framed(json: welcome))
        pump(client)
    }

    /// Si ya había alguien mirando esta terminal, es una Havebee que se cortó y todavía no se notó: manda la nueva.
    private func attach(_ client: Client, to session: Session, from start: Int) {
        if let previous = session.client, previous !== client { drop(previous) }
        session.client = client
        client.session = session
        client.offset = start
        client.liveFrom = session.log.end
        var summary = session.summary
        summary.start = start
        let welcome = GuardianMessage.welcome.framed(json: GuardianWelcome(session: summary))
        if session.master >= 0 {
            // Es lo primero que se le manda: entra entero.
            let sent = welcome.withUnsafeBytes { guardian_send_with_descriptor(client.fd, $0.baseAddress!, $0.count, session.master) }
            guard sent > 0 else { return drop(client) }
            client.outbox.append(welcome.dropFirst(sent))
        } else {
            client.outbox.append(welcome)
        }
        pump(client)
    }

    // MARK: - Mandar

    private func pump(_ client: Client) {
        guard !client.isWaitingToWrite, !client.isGone, clients[ObjectIdentifier(client)] != nil else { return }
        while true {
            while !client.outbox.isEmpty {
                let count = client.outbox.withUnsafeBytes { write(client.fd, $0.baseAddress!, $0.count) }
                if count < 0, errno == EINTR { continue }
                if count < 0, errno == EAGAIN {
                    client.isWaitingToWrite = true
                    client.writing?.resume()
                    return
                }
                guard count > 0 else {
                    // Se fue, pero puede haber dejado algo dicho (que lo cierre): se lee y recién ahí se la suelta.
                    client.isGone = true
                    client.outbox = Data()
                    return
                }
                client.outbox = client.outbox.count == count ? Data() : Data(client.outbox.dropFirst(count))
            }
            guard let next = nextMessage(for: client) else { break }
            client.outbox = next
        }
        if let session = client.session, session.isPaused, session.log.end - client.offset < limits.lag / 4 { resume(session) }
    }

    private func stopWaiting(_ client: Client) {
        guard client.isWaitingToWrite, clients[ObjectIdentifier(client)] != nil else { return }
        client.isWaitingToWrite = false
        client.writing?.suspend()
    }

    private func nextMessage(for client: Client) -> Data? {
        guard let session = client.session else { return nil }
        let log = session.log
        if !client.toldPreamble {
            client.toldPreamble = true
            client.sizedAt = client.offset
            let preamble = client.offset == log.start ? log.preamble : []
            return GuardianMessage.resized.framed(json: log.size(at: client.offset)) + (preamble.isEmpty ? Data() : GuardianMessage.prologue.framed(preamble))
        }
        var limit = 64 << 10
        if !client.toldLive {
            if let resize = log.nextResize(after: client.sizedAt), resize.offset <= client.liveFrom {
                if resize.offset <= client.offset {
                    client.sizedAt = resize.offset
                    return GuardianMessage.resized.framed(json: resize.size)
                }
                limit = min(limit, resize.offset - client.offset)
            }
            guard client.offset < client.liveFrom else {
                client.toldLive = true
                return GuardianMessage.live.framed()
            }
            limit = min(limit, client.liveFrom - client.offset)
        }
        let bytes = log.read(from: client.offset, limit: limit)
        if !bytes.isEmpty {
            client.offset += bytes.count
            return GuardianMessage.output.framed(bytes)
        }
        guard let ending = session.ending, !client.toldEnding else { return nil }
        client.toldEnding = true
        return GuardianMessage.ended.framed(json: ending)
    }

    // MARK: - Terminales

    private func open(_ program: GuardianRequest.Program, id: UUID, size: TerminalSize, note: Data?, prologue: [UInt8]) throws -> Session {
        var arguments = ([program.executable] + program.arguments).map { strdup($0) } + [nil]
        var environment = program.environment.map { strdup($0) } + [nil]
        defer { (arguments + environment).forEach { free($0) } }
        var window = winsize(ws_row: size.rows, ws_col: size.columns, ws_xpixel: 0, ws_ypixel: 0)
        var master: Int32 = -1
        let pid = guardian_spawn_in_terminal(program.executable, &arguments, &environment, program.directory, &window, &master)
        guard pid > 0 else { throw GuardianSocket.failure() }
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        var log = OutputLog(capacity: limits.log, size: size)
        log.append(prologue)
        let session = Session(id: id, pid: pid, directory: program.directory, master: master, note: note, log: log)
        sessions[id] = session

        let reading = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        reading.setEventHandler { [weak self, weak session] in
            guard let self, let session else { return }
            self.readOutput(of: session)
        }
        reading.setCancelHandler { close(master) }
        session.reading = reading
        reading.activate()

        let watching = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        watching.setEventHandler { [weak self, weak session] in
            guard let self, let session else { return }
            self.reap(session)
        }
        session.watching = watching
        watching.activate()
        return session
    }

    /// Lee lo que haya. Devuelve false si ya no va a salir nada más.
    @discardableResult
    private func readOutput(of session: Session) -> Bool {
        guard session.master >= 0, session.reading != nil else { return false }
        var total = 0
        var open = true
        // macOS entrega de a poco: se junta antes de mandar.
        while total < scratch.count {
            let count = read(session.master, scratch.baseAddress! + total, scratch.count - total)
            if count > 0 {
                total += count
                continue
            }
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN { break }
            open = false
            break
        }
        if total > 0 {
            session.log.append(UnsafeRawBufferPointer(rebasing: scratch[0..<total]), keeping: session.client?.offset ?? .max)
            if let client = session.client {
                pump(client)
                if session.client != nil, session.log.end - client.offset > limits.lag { pause(session) }
            }
        }
        if !open { stopReading(session) }
        return open
    }

    private func pause(_ session: Session) {
        guard !session.isPaused, !session.exited, let reading = session.reading else { return }
        session.isPaused = true
        reading.suspend()
    }

    private func resume(_ session: Session) {
        guard session.isPaused else { return }
        session.isPaused = false
        session.reading?.resume()
    }

    /// Cierra la terminal: ya no sale nada más.
    private func stopReading(_ session: Session) {
        guard let reading = session.reading else { return }
        resume(session)
        session.reading = nil
        session.master = -1
        reading.cancel()
        if session.exited { end(session) }
    }

    private func reap(_ session: Session) {
        guard !session.exited else { return }
        var status: Int32 = 0
        let waited = waitpid(session.pid, &status, WNOHANG)
        guard waited != 0 else {
            queue.asyncAfter(deadline: .now() + 0.01) { [weak self, weak session] in
                guard let self, let session else { return }
                self.reap(session)
            }
            return
        }
        session.exited = true
        session.code = waited == session.pid && status & 0x7F == 0 ? (status >> 8) & 0xFF : nil
        session.watching?.cancel()
        session.watching = nil
        resume(session)
        guard session.reading != nil else { return end(session) }
        while readOutput(of: session), hasMore(session) {}
        guard session.reading != nil else { return }
        // Algo que dejó corriendo tiene la terminal abierta: se le da un momento y se cierra igual.
        queue.asyncAfter(deadline: .now() + limits.drain) { [weak self, weak session] in
            guard let self, let session, session.reading != nil else { return }
            self.readOutput(of: session)
            self.stopReading(session)
        }
    }

    private func hasMore(_ session: Session) -> Bool {
        var waiting = pollfd(fd: session.master, events: Int16(POLLIN), revents: 0)
        return session.master >= 0 && poll(&waiting, 1, 0) > 0
    }

    private func end(_ session: Session) {
        guard session.ending == nil else { return }
        session.ending = GuardianEnding(code: session.code)
        if let client = session.client { pump(client) }
        if session.isForgotten { sessions[session.id] = nil }
        checkIdle()
    }

    private func resize(_ session: Session, _ size: TerminalSize) {
        guard size.columns > 0, size.rows > 0, session.master >= 0 else { return }
        session.log.resize(size)
        var window = winsize(ws_row: size.rows, ws_col: size.columns, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(session.master, TIOCSWINSZ, &window)
    }

    /// SIGTERM; si no alcanza, SIGHUP (como al cerrar la ventana de una terminal), y al final SIGKILL a todo su grupo.
    /// El número sigue siendo suyo hasta que `reap` lo suelta.
    private func finish(_ session: Session, _ how: GuardianFinish) {
        let steps: [(after: TimeInterval, signal: Int32)] = how.letsItSave
            ? [(0, SIGTERM), (how.grace, SIGKILL)] : [(0, SIGTERM), (how.grace / 2, SIGHUP), (how.grace, SIGKILL)]
        for step in steps {
            let send: @Sendable () -> Void = { [weak session] in
                guard let session, !session.exited else { return }
                kill(step.signal == SIGKILL && getpgid(session.pid) == session.pid ? -session.pid : session.pid, step.signal)
            }
            if step.after == 0 { send() } else { queue.asyncAfter(deadline: .now() + step.after, execute: send) }
        }
    }

    // MARK: - Sin nada que cuidar

    /// Sin programas corriendo y sin nadie conectado, espera un rato por si Havebee está volviendo y se va.
    private func checkIdle() {
        idleSince += 1
        guard isIdle else { return }
        let since = idleSince
        queue.asyncAfter(deadline: .now() + limits.idle) { [weak self] in
            guard let self, self.idleSince == since, self.isIdle, !self.closing else { return }
            self.closing = true
            self.onIdle()
        }
    }

    private func checkAlone(again: Bool = false) {
        aloneSince += 1
        guard isAlone else { return }
        let since = aloneSince
        queue.asyncAfter(deadline: .now() + (again ? limits.reminder : limits.alone)) { [weak self] in
            guard let self, self.aloneSince == since, self.isAlone, !self.closing else { return }
            self.onAlone()
            self.checkAlone(again: true)
        }
    }

    private var isAlone: Bool {
        !sessions.values.contains { $0.client != nil } && sessions.values.contains { !$0.exited && !$0.isForgotten }
    }

    private var isIdle: Bool { clients.isEmpty && !sessions.values.contains { !$0.exited } }
}
