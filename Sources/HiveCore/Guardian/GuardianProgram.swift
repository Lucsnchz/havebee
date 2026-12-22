import Foundation

/// El programa del guardián (`hive-host`).
public enum GuardianProgram {
    /// Lo que tienen los agentes para guardar la conversación si macOS le pide que cierre (al salir de tu sesión).
    static let grace: TimeInterval = 5

    /// `arguments`: el programa y la dirección del socket, que ya viene escuchando en el descriptor 3.
    public static func run(_ arguments: [String]) -> Never {
        var kind = stat()
        guard arguments.count > 1, fstat(3, &kind) == 0, kind.st_mode & S_IFMT == S_IFSOCK else {
            FileHandle.standardError.write(Data("hive-host: lo abre Havebee, no hace nada solo.\n".utf8))
            exit(64)
        }
        chdir("/")
        let address = arguments[1]
        let leave: @Sendable () -> Never = {
            // Primero el archivo: si Havebee llega justo ahora, no lo encuentra y abre otro guardián.
            unlink(address)
            exit(0)
        }
        let limits = GuardianServer.Limits.forProgram(ProcessInfo.processInfo.environment)
        let server = GuardianServer(listener: 3, trust: .sameSigner(), limits: limits) { leave() }
        signal(SIGHUP, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let closing = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        closing.setEventHandler { server.finishAll(within: grace) { leave() } }
        closing.activate()
        server.start()
        withExtendedLifetime(closing) { dispatchMain() }
    }
}

extension GuardianServer.Limits {
    /// `HIVE_HOST_IDLE`: segundos que sigue abierto sin nada que cuidar (para las pruebas).
    static func forProgram(_ environment: [String: String]) -> Self {
        var limits = Self()
        if let idle = environment["HIVE_HOST_IDLE"].flatMap(TimeInterval.init) { limits.idle = idle }
        return limits
    }
}
