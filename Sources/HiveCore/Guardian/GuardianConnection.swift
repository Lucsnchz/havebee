import CGuardian
import Foundation

/// La conexión de Havebee con una terminal del guardián.
///
/// Lee en su propio hilo y entrega en la cola principal, en orden. Si la pantalla no llega a dibujar, deja de leer: el
/// guardián lo nota y el programa espera.
public final class GuardianConnection: @unchecked Sendable {
    public enum Event: Sendable {
        /// Está abierta. `terminal` es para escribirle directo, y pasa a ser de quien la recibe; nil si ya terminó.
        case opened(GuardianSession, terminal: Int32?)
        /// Cómo estaba la terminal donde empieza lo que sigue, si falta el principio.
        case prologue([UInt8])
        case output([UInt8])
        /// Lo que sigue se dibujó para este tamaño.
        case resized(TerminalSize)
        /// Lo que sigue está pasando ahora.
        case live
        case ended(GuardianEnding)
        /// Se cortó sin que el programa terminara, o no se pudo abrir.
        case lost(POSIXErrorCode)
    }

    private let deliver: @MainActor (Event) -> Void
    private let trust: GuardianTrust
    /// Cuánto se espera a que conteste. Si está colgado, una terminal nueva se abre sin él.
    private let patience: TimeInterval
    /// Lo que se manda va por acá, en orden, y espera a que haya conexión.
    private let sending = DispatchQueue(label: "havebee.guardian.sending")
    private var fd: Int32 = -1 // solo en `sending`
    private var waiting: [Data] = []
    /// Cuántas entregas pueden estar esperando a la cola principal.
    private let room = DispatchSemaphore(value: 8)
    private let state = NSCondition()
    private var isClosed = false
    /// Ya está abierta, o se sabe que no se va a abrir.
    private var isSettled = false

    public init(trust: GuardianTrust, patience: TimeInterval = 5, deliver: @escaping @MainActor (Event) -> Void) {
        self.trust = trust
        self.patience = patience
        self.deliver = deliver
    }

    /// `connect` puede tardar (abre al guardián si no está): corre en el hilo de esta conexión.
    public func open(_ request: GuardianRequest, prologue: [UInt8] = [], connect: @escaping @Sendable () throws -> Int32) {
        let thread = Thread { [self] in run(request, prologue, connect) }
        thread.name = "havebee.guardian.reading"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    public func resize(_ size: TerminalSize) { send(GuardianMessage.resize.framed(json: size)) }
    public func note(_ note: Data) { send(GuardianMessage.note.framed(note)) }
    public func finish(_ how: GuardianFinish) { send(GuardianMessage.finish.framed(json: how)) }
    /// Ya se leyó cómo terminó.
    public func forget() { send(GuardianMessage.forget.framed()) }

    /// Espera a que salga lo que se mandó, antes de cerrar Havebee. Si se está abriendo o no contesta, hasta `patience`.
    public func flush(patience: TimeInterval = 2) {
        let deadline = Date().addingTimeInterval(patience)
        state.lock()
        while !isSettled, state.wait(until: deadline) {}
        state.unlock()
        let sent = DispatchSemaphore(value: 0)
        sending.async { sent.signal() }
        _ = sent.wait(timeout: .now() + max(0.1, deadline.timeIntervalSinceNow))
    }

    /// Suelta la terminal sin cortar el programa. Lo que ya se mandó llega.
    public func close() {
        state.withLock { isClosed = true }
        sending.async { [self] in
            if fd >= 0 { shutdown(fd, SHUT_RDWR) }
        }
    }

    private func send(_ message: Data) {
        sending.async { [self] in
            guard fd >= 0 else {
                waiting.append(message)
                return
            }
            write(message, to: fd)
        }
    }

    /// Un mensaje a medias no se puede seguir: si no entra, se corta, y lo cuenta quien lee.
    private func write(_ message: Data, to socket: Int32) {
        do { try GuardianSocket.sendAll(message, to: socket) } catch { shutdown(socket, SHUT_RDWR) }
    }

    // MARK: - El hilo que lee

    private func settle() {
        state.withLock {
            isSettled = true
            state.broadcast()
        }
    }

    private func run(_ request: GuardianRequest, _ prologue: [UInt8], _ connect: @Sendable () throws -> Int32) {
        defer { settle() }
        // Si el guardián se estaba yendo justo cuando se le pidió, se prueba de nuevo: esta vez abre otro.
        for attempt in 0..<2 {
            do {
                let socket = try connect()
                defer { sending.sync { fd = -1; Darwin.close(socket) } }
                GuardianSocket.limit(socket, reading: patience, writing: patience)
                var hello = try Self.proof(for: socket, trust: trust)
                if !prologue.isEmpty { hello += GuardianMessage.prologue.framed(prologue) }
                try GuardianSocket.sendAll(hello + GuardianMessage.request.framed(json: request), to: socket)
                if try read(socket) { return }
                throw POSIXError(.ECONNRESET)
            } catch {
                let error = (error as? POSIXError)?.code ?? .EIO
                guard attempt == 1 || request.action != .start || error == .ETIMEDOUT || error == .EPERM else { continue }
                return give(.lost(error))
            }
        }
    }

    /// Lo que hay que mandarle antes de pedirle algo, si es el nuestro. Hasta acá no se le contó nada.
    private static func proof(for socket: Int32, trust: GuardianTrust) throws -> Data {
        var inbox = GuardianInbox()
        var buffer = [UInt8](repeating: 0, count: 256)
        while true {
            let count = Darwin.read(socket, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw count < 0 ? GuardianSocket.timedFailure() : POSIXError(.ECONNRESET) }
            buffer.withUnsafeBytes { inbox.add(UnsafeRawBufferPointer(rebasing: $0[0..<count])) }
            guard let (kind, payload) = try inbox.next() else { continue }
            guard kind == .challenge, trust.accepts(socket) else { throw POSIXError(.EPERM) }
            return GuardianMessage.proof.framed(payload)
        }
    }

    /// Devuelve false si se cortó antes de que contestara.
    private func read(_ socket: Int32) throws -> Bool {
        var inbox = GuardianInbox()
        var terminal: Int32 = -1
        var isOpen = false
        var hasEnded = false
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 << 10, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            let count: Int
            if isOpen {
                count = Darwin.read(socket, buffer.baseAddress!, buffer.count)
                if count < 0, errno == EINTR { continue }
            } else {
                var passed: Int32 = -1
                count = guardian_receive_with_descriptor(socket, buffer.baseAddress!, buffer.count, &passed)
                if passed >= 0 { terminal = passed }
            }
            guard count > 0 else {
                if !isOpen, terminal >= 0 { Darwin.close(terminal) }
                if !isOpen, count < 0, errno == EAGAIN { throw POSIXError(.ETIMEDOUT) }
                if isOpen, !hasEnded, !(state.withLock { isClosed }) { give(.lost(.ECONNRESET)) }
                return isOpen
            }
            inbox.add(UnsafeRawBufferPointer(rebasing: buffer[0..<count]))
            var output: [UInt8] = []
            while let (kind, payload) = try inbox.next() {
                if kind == .output {
                    output += payload
                    continue
                }
                if !output.isEmpty {
                    give(.output(output))
                    output = []
                }
                switch kind {
                case .welcome:
                    let welcome = GuardianMessage.decode(GuardianWelcome.self, from: payload)
                    guard let session = welcome?.session else {
                        if terminal >= 0 { Darwin.close(terminal) }
                        give(.lost(welcome?.failure.flatMap(POSIXErrorCode.init(rawValue:)) ?? .EPROTO))
                        return true
                    }
                    isOpen = true
                    // De acá en más espera lo que tarde el programa en escribir.
                    GuardianSocket.limit(socket, reading: 0)
                    give(.opened(session, terminal: terminal >= 0 ? terminal : nil))
                    sending.sync {
                        fd = socket
                        for message in waiting { write(message, to: socket) }
                        waiting = []
                        // La soltaron mientras se abría.
                        if state.withLock({ isClosed }) { shutdown(socket, SHUT_RDWR) }
                    }
                    settle()
                case .prologue:
                    give(.prologue(Array(payload)))
                case .resized:
                    if let size = GuardianMessage.decode(TerminalSize.self, from: payload) { give(.resized(size)) }
                case .live:
                    give(.live)
                case .ended:
                    hasEnded = true
                    if let ending = GuardianMessage.decode(GuardianEnding.self, from: payload) { give(.ended(ending)) }
                default: break
                }
            }
            if !output.isEmpty { give(.output(output)) }
        }
    }

    private func give(_ event: Event) {
        room.wait()
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { deliver(event) }
            room.signal()
        }
    }

    // MARK: - Preguntas sueltas

    /// Qué terminales tiene un guardián. Espera la respuesta hasta `timeout`: si no llega, falla con `ETIMEDOUT`.
    public static func sessions(of connect: () throws -> Int32, trust: GuardianTrust, timeout: TimeInterval = 2) throws -> [GuardianSession] {
        let socket = try connect()
        defer { Darwin.close(socket) }
        GuardianSocket.limit(socket, reading: timeout, writing: timeout)
        try GuardianSocket.sendAll(try proof(for: socket, trust: trust) + GuardianMessage.request.framed(json: GuardianRequest(.list)), to: socket)
        var inbox = GuardianInbox()
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 << 10, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            let count = Darwin.read(socket, buffer.baseAddress!, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw count < 0 ? GuardianSocket.timedFailure() : POSIXError(.ECONNRESET) }
            inbox.add(UnsafeRawBufferPointer(rebasing: buffer[0..<count]))
            guard let (kind, payload) = try inbox.next(), kind == .welcome else { continue }
            return GuardianMessage.decode(GuardianWelcome.self, from: payload)?.sessions ?? []
        }
    }

    /// Cierra una terminal que ya no es de nadie. `letsItSave`: es de un agente. Un shell solo suelta lo que dejó
    /// corriendo de fondo si se le cierra la ventana (SIGHUP).
    @MainActor
    public static func discard(_ id: UUID, letsItSave: Bool, trust: GuardianTrust, connect: @escaping @Sendable () throws -> Int32) {
        // Se retiene sola hasta que termina.
        var own: GuardianConnection?
        let connection = GuardianConnection(trust: trust) { event in
            switch event {
            case .opened(_, let terminal): if let terminal { Darwin.close(terminal) }
            case .ended:
                own?.forget()
                own?.close()
                own = nil
            case .lost: own = nil
            case .prologue, .output, .resized, .live: break
            }
        }
        own = connection
        connection.open(GuardianRequest(.attach, id: id), connect: connect)
        connection.finish(GuardianFinish(grace: letsItSave ? 8 : 2, letsItSave: letsItSave))
    }
}
