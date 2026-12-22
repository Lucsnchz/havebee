import Foundation

/// El programa del guardián (`hive-host`).
public enum GuardianProgram {
    /// Lo que tienen los agentes para guardar la conversación si macOS le pide que cierre (al salir de tu sesión).
    static let grace: TimeInterval = 5

    /// `arguments`: el programa, la dirección del socket, que ya viene escuchando en el descriptor 3, y dónde está Havebee.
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
        let server = GuardianServer(listener: 3, trust: .sameSigner(), limits: limits, onAlone: { showMenu(arguments) }) { leave() }
        signal(SIGHUP, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let closing = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        closing.setEventHandler { server.finishAll(within: grace) { leave() } }
        closing.activate()
        server.start()
        withExtendedLifetime(closing) { dispatchMain() }
    }

    /// Pone el ícono en la barra de menú. Si ya hay uno, el nuevo se va solo.
    private static func showMenu(_ arguments: [String]) {
        // <versión>/guardian.bundle/Contents/MacOS/hive-host
        var folder = URL(fileURLWithPath: arguments[0])
        for _ in 0..<4 { folder.deleteLastPathComponent() }
        let program = folder.appendingPathComponent(GuardianHost.menu).appendingPathComponent(GuardianHost.menuProgram).path
        guard FileManager.default.isExecutableFile(atPath: program) else { return }
        let directory = URL(fileURLWithPath: arguments[1]).deletingLastPathComponent().path
        guard !GuardianPlace.isWatched(URL(fileURLWithPath: directory)) else { return }
        // En el idioma de Havebee, que puede no ser el de la Mac.
        let language = Bundle.main.bundleIdentifier.map { AppLanguage.chosen(domain: $0) } ?? .system
        try? GuardianHost.spawn(program, [directory, arguments.count > 2 ? arguments[2] : ""] + (language == .system ? [] : ["-AppleLanguages", "(\(language.rawValue))"]),
                                environment: ProcessInfo.processInfo.environment)
    }
}

extension GuardianServer.Limits {
    /// Para las pruebas. `HIVE_HOST_IDLE`: segundos que sigue abierto sin nada que cuidar. `HIVE_HOST_ALONE`: los que
    /// espera a Havebee antes de poner el ícono.
    static func forProgram(_ environment: [String: String]) -> Self {
        var limits = Self()
        if let idle = environment["HIVE_HOST_IDLE"].flatMap(TimeInterval.init) { limits.idle = idle }
        if let alone = environment["HIVE_HOST_ALONE"].flatMap(TimeInterval.init) { limits.alone = alone }
        return limits
    }
}
