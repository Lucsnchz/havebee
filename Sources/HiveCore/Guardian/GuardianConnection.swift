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

    public init(trust: GuardianTrust, deliver: @escaping @MainActor (Event) -> Void) {
        self.trust = trust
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

    /// Espera a que salga lo que se mandó, antes de cerrar Havebee. Si todavía se está abriendo, hasta `patience`.
    public func flush(patience: TimeInterval = 2) {
        let deadline = Date().addingTimeInterval(patience)
        state.lock()
        while !isSettled, state.wait(until: deadline) {}
        state.unlock()
        sending.sync {}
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
            // Si se cortó, lo cuenta quien lee.
            try? GuardianSocket.sendAll(message, to: fd)
        }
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
                if !prologue.isEmpty { try GuardianSocket.sendAll(GuardianMessage.prologue.framed(prologue), to: socket) }
                try GuardianSocket.sendAll(GuardianMessage.request.framed(json: request), to: socket)
                if try read(socket) { return }
                throw POSIXError(.ECONNRESET)
            } catch {
                guard attempt == 1 || request.action != .start else { continue }
                return give(.lost((error as? POSIXError)?.code ?? .EIO))
            }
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
                    guard let welcome = GuardianMessage.decode(GuardianWelcome.self, from: payload), let session = welcome.session, trust.accepts(socket) else {
                        if terminal >= 0 { Darwin.close(terminal) }
                        // No es el nuestro, o no pudo: que no quede nada corriendo ahí.
                        try? GuardianSocket.sendAll(GuardianMessage.finish.framed(json: GuardianFinish(grace: 0, forgets: true)), to: socket)
                        let failure = GuardianMessage.decode(GuardianWelcome.self, from: payload)?.failure
                        give(.lost(failure.flatMap(POSIXErrorCode.init(rawValue:)) ?? .EPERM))
                        return true
                    }
                    isOpen = true
                    give(.opened(session, terminal: terminal >= 0 ? terminal : nil))
                    sending.sync {
                        fd = socket
                        for message in waiting { try? GuardianSocket.sendAll(message, to: socket) }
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

    /// Qué terminales tiene un guardián. Espera la respuesta, hasta `timeout`.
    public static func sessions(of connect: () throws -> Int32, trust: GuardianTrust, timeout: TimeInterval = 2) throws -> [GuardianSession] {
        let socket = try connect()
        defer { Darwin.close(socket) }
        var limit = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - timeout.rounded(.down)) * 1_000_000))
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        try GuardianSocket.sendAll(GuardianMessage.request.framed(json: GuardianRequest(.list)), to: socket)
        var inbox = GuardianInbox()
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 << 10, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            let count = Darwin.read(socket, buffer.baseAddress!, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw count < 0 ? GuardianSocket.failure() : POSIXError(.ECONNRESET) }
            inbox.add(UnsafeRawBufferPointer(rebasing: buffer[0..<count]))
            guard let (kind, payload) = try inbox.next(), kind == .welcome else { continue }
            guard trust.accepts(socket) else { throw POSIXError(.EPERM) }
            return GuardianMessage.decode(GuardianWelcome.self, from: payload)?.sessions ?? []
        }
    }

    /// Cierra una terminal que ya no es de nadie.
    @MainActor
    public static func discard(_ id: UUID, trust: GuardianTrust, connect: @escaping @Sendable () throws -> Int32) {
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
        connection.finish(GuardianFinish(grace: 8, letsItSave: true))
    }
}
