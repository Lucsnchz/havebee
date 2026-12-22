import CGuardian
import CryptoKit
import Foundation

/// Cómo llegar al guardián (los tests ponen el suyo).
public struct GuardianAccess: Sendable {
    public var trust: GuardianTrust
    /// Una conexión con el de esta versión. Si no está, lo abre: puede tardar.
    public var connect: @Sendable () throws -> Int32
    /// Los que ya están abiertos, de cualquier versión.
    public var running: @Sendable () -> [@Sendable () throws -> Int32]
    public var removeUnused: @Sendable () -> Void

    public init(trust: GuardianTrust, connect: @escaping @Sendable () throws -> Int32,
                running: @escaping @Sendable () -> [@Sendable () throws -> Int32], removeUnused: @escaping @Sendable () -> Void = {}) {
        self.trust = trust
        self.connect = connect
        self.running = running
        self.removeUnused = removeUnused
    }
}

/// Encuentra al guardián de esta versión, o lo abre.
///
/// Corre desde una copia propia: si corriera desde Havebee.app, al actualizarla macOS les sacaría el micrófono y las
/// carpetas a los agentes que siguen (ver `docs/specs/agentes-que-siguen.md`, 5.1). Cada versión tiene la suya, y las
/// viejas siguen atendiendo lo que ya tenían.
public struct GuardianHost: Sendable {
    /// El paquete que viene en la app. Al lado está el del ícono de la barra de menú.
    let source: URL
    /// Las copias y los sockets.
    let directory: URL
    let version: String
    let trust: GuardianTrust
    /// Lo que se le agrega a su entorno (para las pruebas).
    var environment: [String: String] = [:]

    private static let program = "Contents/MacOS/hive-host"
    private static let package = "guardian.bundle"
    static let menu = "menu.app"
    static let menuProgram = "Contents/MacOS/havebee-menu"
    /// Con esto abierto hay un ícono; dos guardianes no ponen dos.
    static let menuLock = "menu.lock"

    /// nil si la app no trae al guardián.
    public init?(source: URL, directory: URL, trust: GuardianTrust = .sameSigner()) {
        guard let program = try? Data(contentsOf: source.appendingPathComponent(Self.program), options: .mappedIfSafe) else { return nil }
        self.source = source
        self.directory = directory
        self.trust = trust
        let menu = try? Data(contentsOf: source.deletingLastPathComponent().appendingPathComponent(Self.menu).appendingPathComponent(Self.menuProgram), options: .mappedIfSafe)
        var hash = SHA256()
        hash.update(data: program)
        if let menu { hash.update(data: menu) }
        version = hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private func socket(_ version: String) -> String { directory.appendingPathComponent("\(version).sock").path }

    /// Una conexión con el guardián de esta versión. Si no está, lo abre.
    public func connect() throws -> Int32 {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard chmod(directory.path, 0o700) == 0 else { throw GuardianSocket.failure() }
        let address = socket(version)
        // Dos terminales que se abren juntas no abren dos guardianes.
        let lock = Darwin.open(directory.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw GuardianSocket.failure() }
        defer { close(lock) }
        while flock(lock, LOCK_EX) != 0 {
            guard errno == EINTR else { throw GuardianSocket.failure() }
        }
        if let fd = try? GuardianSocket.connect(to: address) { return fd }
        try install()
        let listener = try GuardianSocket.listen(at: address)
        defer { close(listener) }
        try launch(address, listener: listener)
        return try GuardianSocket.connect(to: address)
    }

    /// Lo que usa Havebee.
    public var access: GuardianAccess {
        GuardianAccess(trust: trust, connect: { try connect() }, running: { running() }, removeUnused: { removeUnused() })
    }

    /// Las conexiones con los guardianes que estén abiertos, de cualquier versión. No abre ninguno.
    public func running() -> [@Sendable () throws -> Int32] { Self.running(in: directory) }

    static func running(in directory: URL) -> [@Sendable () throws -> Int32] {
        sockets(in: directory).filter { address in
            guard let fd = try? GuardianSocket.connect(to: address) else { return false }
            close(fd)
            return true
        }.map { address in { try GuardianSocket.connect(to: address) } }
    }

    /// Borra las copias de versiones que ya no cuidan nada.
    public func removeUnused() {
        let files = FileManager.default
        let names = (try? files.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name != "lock" && name != Self.menuLock {
            let version = (name as NSString).deletingPathExtension
            guard version != self.version else { continue }
            if let fd = try? GuardianSocket.connect(to: socket(version)) {
                close(fd)
            } else {
                try? files.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    private static func sockets(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasSuffix(".sock") }.sorted().map { directory.appendingPathComponent($0).path }
    }

    private var installed: URL { directory.appendingPathComponent(version, isDirectory: true).appendingPathComponent(Self.package, isDirectory: true) }

    /// Copia el paquete. Primero con otro nombre: una copia a medias no se usa nunca.
    private func install() throws {
        let files = FileManager.default
        let program = installed.appendingPathComponent(Self.program)
        guard !files.contentsEqual(atPath: program.path, andPath: source.appendingPathComponent(Self.program).path) else { return }
        let folder = installed.deletingLastPathComponent()
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: partial) }
        try files.createDirectory(at: partial, withIntermediateDirectories: false)
        // El guardián al final: con él en su lugar, está todo.
        for name in [Self.menu, Self.package] {
            let original = name == Self.package ? source : source.deletingLastPathComponent().appendingPathComponent(name)
            guard files.fileExists(atPath: original.path) else { continue }
            let copy = partial.appendingPathComponent(name), place = folder.appendingPathComponent(name)
            try files.copyItem(at: original, to: copy)
            try? files.removeItem(at: place)
            try files.moveItem(at: copy, to: place)
        }
    }

    private func launch(_ address: String, listener: Int32) throws {
        // Havebee.app/Contents/Helpers/guardian.bundle
        let app = source.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        // Lo que abre lleva su propio entorno: a él no le hace falta el tuyo.
        let own = ProcessInfo.processInfo.environment.filter { ["HOME", "USER", "LOGNAME", "TMPDIR", "PATH", "__CF_USER_TEXT_ENCODING"].contains($0.key) }
        try Self.spawn(installed.appendingPathComponent(Self.program).path, [address, app.path], environment: own.merging(environment) { $1 }, listener: listener)
    }

    /// Abre un programa suelto, que no depende de este.
    static func spawn(_ program: String, _ arguments: [String], environment: [String: String], listener: Int32 = -1) throws {
        var arguments = ([program] + arguments).map { strdup($0) } + [nil]
        var variables = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (arguments + variables).forEach { free($0) } }
        var pid: pid_t = 0
        let error = guardian_spawn_detached(program, &arguments, &variables, listener, &pid)
        guard error == 0 else { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
        // Vive más que quien lo abre, pero si termina antes hay que soltarlo.
        let child = pid
        Thread.detachNewThread {
            var status: Int32 = 0
            while waitpid(child, &status, 0) < 0, errno == EINTR {}
        }
    }
}
