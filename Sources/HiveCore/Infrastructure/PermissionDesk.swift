import Darwin
import Foundation

/// Un pedido de permiso que Claude dejó esperando.
public struct PermissionAsk: Equatable, Sendable {
    /// Al azar, uno por pedido.
    public let id: UUID
    public let sessionId: UUID
    public let launchId: UUID
    public let payload: JSONValue

    public init(id: UUID, sessionId: UUID, launchId: UUID, payload: JSONValue) {
        self.id = id
        self.sessionId = sessionId
        self.launchId = launchId
        self.payload = payload
    }
}

/// Atiende los pedidos de permiso (ver `PermissionBridge`). Cada uno llega por su propia conexión y la
/// respuesta sale por esa misma: no hay archivos donde otro programa pueda dejar una de antemano, y si el hook
/// o la app se cierran, el otro lo sabe enseguida.
///
/// La carpeta y el socket son solo del usuario. No protege de un programa que ya corre con tu usuario: ese
/// puede reemplazar el socket, los ajustes o a Claude mismo.
public final class PermissionDesk: @unchecked Sendable {
    public enum Event: Equatable, Sendable {
        /// Hay que contestar con `hold` en el momento o el hook se va.
        case asked(PermissionAsk)
        /// Se cortó la conexión. `delivered`: el hook confirmó que recibió la respuesta.
        case ended(UUID, delivered: Bool)
    }

    public enum Failure: Error, Equatable {
        /// La carpeta es de otro usuario o es un enlace a otro lado.
        case unsafeFolder
        case pathTooLong
        case system(Int32)
    }

    static let socketName = "hive.sock"
    static let greeting = "hive-permission-1"
    private static let callerLimit = 32
    /// Cuánto tiene un hook para mandar el pedido entero, o para confirmar la respuesta.
    private static let patience: TimeInterval = 3
    /// Cuánto se deja de recibir pedidos si el sistema no tiene lugar. Es menos de lo que espera un hook: los que
    /// llegan mientras tanto todavía entran.
    private static let pause: TimeInterval = 2

    /// Una conexión. Solo se toca en `queue`.
    private final class Caller: @unchecked Sendable {
        let source: DispatchSourceRead
        var fd: Int32 { Int32(source.handle) }
        var received = Data()
        var id: UUID?
        var isAnswered = false

        init(source: DispatchSourceRead) { self.source = source }
    }

    private let folder: URL
    /// Los tests la cambian para simular un sistema sin lugar para otra conexión. Antes de `start`.
    var acceptConnection: @Sendable (Int32) -> Int32 = { Darwin.accept($0, nil, nil) }
    /// Todo lo de abajo se toca solo en esta cola.
    private let queue = DispatchQueue(label: "hive.permissions", qos: .userInitiated)
    private var listener: DispatchSourceRead?
    private var isPaused = false
    private var inode: ino_t = 0
    private var callers: [Int32: Caller] = [:]
    private var handler: (@Sendable (Event) -> Void)?

    public init(folder: URL) {
        self.folder = folder
    }

    deinit { closeAll() }

    private var socketPath: String { folder.appendingPathComponent(Self.socketName).path }

    /// Empieza a escuchar. `handler` se llama en una cola propia.
    public func start(_ handler: @escaping @Sendable (Event) -> Void) throws {
        try queue.sync {
            closeAll()
            let fd = try listen()
            self.handler = handler
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.accept(fd) }
            source.setCancelHandler { close(fd) }
            source.resume()
            listener = source
        }
    }

    /// Deja de escuchar y suelta a los que esperan: cada uno sigue en su terminal.
    public func stop() {
        queue.sync { closeAll() }
    }

    /// Avisa que el pedido está a la vista: el hook espera.
    public func hold(_ id: UUID) {
        queue.async { [self] in
            guard let caller = caller(id) else { return }
            send("wait", to: caller)
        }
    }

    /// Una sola respuesta por pedido, y solo a quien lo hizo.
    public func answer(_ id: UUID, allow: Bool) {
        queue.async { [self] in
            guard let caller = caller(id), !caller.isAnswered else { return }
            caller.isAnswered = true
            send(allow ? "allow" : "deny", to: caller)
            hangUpLater(caller)
        }
    }

    /// Suelta el pedido sin contestarlo.
    public func dismiss(_ id: UUID) {
        queue.async { [self] in
            if let caller = caller(id) { hangUp(caller, tells: false) }
        }
    }

    // MARK: - En la cola

    private func caller(_ id: UUID) -> Caller? { callers.values.first { $0.id == id } }

    private func closeAll() {
        guard let listener else { return }
        listener.cancel()
        resume(listener)
        self.listener = nil
        handler = nil
        for caller in callers.values { hangUp(caller, tells: false) }
        // Otra copia de la app pudo poner el suyo en el mismo lugar.
        var info = stat()
        if lstat(socketPath, &info) == 0, info.st_ino == inode { unlink(socketPath) }
    }

    private func listen() throws -> Int32 {
        try prepareFolder()
        let path = Array(socketPath.utf8CString)
        var address = sockaddr_un()
        guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.pathTooLong }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.map(UInt8.init(bitPattern:))) }
        // El que dejó una ejecución anterior.
        if unlink(socketPath) != 0, errno != ENOENT { throw Failure.system(errno) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.system(errno) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        var info = stat()
        guard bound == 0, chmod(socketPath, 0o600) == 0, lstat(socketPath, &info) == 0, Self.prepare(fd), Darwin.listen(fd, 16) == 0 else {
            let error = errno
            close(fd)
            throw Failure.system(error)
        }
        inode = info.st_ino
        return fd
    }

    private func prepareFolder() throws {
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        if mkdir(folder.path, 0o700) != 0, errno != EEXIST { throw Failure.system(errno) }
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), chmod(folder.path, 0o700) == 0 else {
            throw Failure.unsafeFolder
        }
    }

    /// Sin esperar nunca al otro lado, y sin que lo hereden las terminales: si no, cerrarlo acá no cortaría la conexión.
    private static func prepare(_ fd: Int32) -> Bool {
        fcntl(fd, F_SETFL, O_NONBLOCK) == 0 && fcntl(fd, F_SETFD, FD_CLOEXEC) == 0
    }

    private func accept(_ listening: Int32) {
        while true {
            let fd = acceptConnection(listening)
            guard fd >= 0 else {
                if ![EAGAIN, EINTR, ECONNABORTED].contains(errno) { pause() }
                return
            }
            var user = uid_t(), group = gid_t(), on: Int32 = 1
            guard getpeereid(fd, &user, &group) == 0, user == getuid(), callers.count < Self.callerLimit, Self.prepare(fd),
                  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                close(fd)
                continue
            }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            let caller = Caller(source: source)
            callers[fd] = caller
            source.setEventHandler { [weak self, weak caller] in
                if let caller { self?.read(caller) }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            hangUpLater(caller)
        }
    }

    /// Sin lugar para otra conexión, insistir ocuparía el procesador: se vuelve a probar en un rato. Los que ya
    /// esperan siguen como si nada, y al que no entró macOS lo corta: se contesta en la terminal.
    private func pause() {
        guard let listener, !isPaused else { return }
        isPaused = true
        listener.suspend()
        queue.asyncAfter(deadline: .now() + Self.pause) { [weak self] in
            if let self, self.listener === listener { resume(listener) }
        }
    }

    private func resume(_ listener: DispatchSourceRead) {
        guard isPaused else { return }
        isPaused = false
        listener.resume()
    }

    private func read(_ caller: Caller) {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        var ended = false
        while !ended {
            let count = Darwin.read(caller.fd, &chunk, chunk.count)
            if count > 0 {
                caller.received.append(contentsOf: chunk[0..<count])
                ended = caller.received.count > PermissionBridge.sizeLimit + 1024
            } else if count == 0 || errno != EINTR {
                if count < 0, errno == EAGAIN { break }
                ended = true
            }
        }
        guard let id = caller.id else {
            guard !ended else { return hangUp(caller, tells: false) }
            return open(caller)
        }
        // Lo único que puede decir después del pedido es que recibió la respuesta.
        let confirmed = caller.isAnswered && caller.received == Data("ok \(id.uuidString)\n".utf8)
        if confirmed { handler?(.ended(id, delivered: true)) }
        if ended || !caller.received.isEmpty { hangUp(caller, tells: !confirmed) }
    }

    /// Lee el pedido cuando llegó entero: un renglón con quién lo hace y cuánto mide, y lo que recibió el hook.
    private func open(_ caller: Caller) {
        guard let end = caller.received.firstIndex(of: UInt8(ascii: "\n")) else {
            if caller.received.count > 512 { hangUp(caller, tells: false) }
            return
        }
        let fields = String(decoding: caller.received[..<end], as: UTF8.self).components(separatedBy: "\t")
        guard fields.count == 5, fields[0] == Self.greeting, let session = UUID(uuidString: fields[1]), let launch = UUID(uuidString: fields[2]),
              let id = UUID(uuidString: fields[3]), self.caller(id) == nil, let size = Int(fields[4]), (1...PermissionBridge.sizeLimit).contains(size),
              caller.received.count - end - 1 <= size else { return hangUp(caller, tells: false) }
        guard caller.received.count - end - 1 == size else { return }
        guard let payload = JSONValue.parse(Data(caller.received[(end + 1)...])) else { return hangUp(caller, tells: false) }
        caller.id = id
        caller.received = Data()
        handler?(.asked(PermissionAsk(id: id, sessionId: session, launchId: launch, payload: payload)))
    }

    private func send(_ word: String, to caller: Caller) {
        guard let id = caller.id else { return }
        let line = Array("\(word) \(id.uuidString)\n".utf8)
        if write(caller.fd, line, line.count) != line.count { hangUp(caller, tells: true) }
    }

    /// Si todavía le falta mandar el pedido o confirmar la respuesta, no lo espera más.
    private func hangUpLater(_ caller: Caller) {
        queue.asyncAfter(deadline: .now() + Self.patience) { [weak self, weak caller] in
            guard let self, let caller, callers[caller.fd] === caller, caller.id == nil || caller.isAnswered else { return }
            hangUp(caller, tells: true)
        }
    }

    private func hangUp(_ caller: Caller, tells: Bool) {
        guard callers[caller.fd] === caller else { return }
        callers[caller.fd] = nil
        shutdown(caller.fd, SHUT_RDWR)
        caller.source.cancel()
        if tells, let id = caller.id { handler?(.ended(id, delivered: false)) }
    }
}
