import Foundation

/// La versión del Codex instalado. Con una opción que no conoce, Codex no arranca: las que son nuevas
/// se le pasan solo si se sabe que las tiene.
struct CodexVersion: Equatable, Sendable {
    var major: Int
    var minor: Int

    /// Lee lo que contesta `codex --version` («codex-cli 0.179.0»).
    init?(output: String) {
        guard let version = output.split(whereSeparator: \.isWhitespace).last else { return nil }
        let parts = version.split(separator: ".")
        guard parts.count >= 3, let major = Int(parts[0]), let minor = Int(parts[1]) else { return nil }
        self.major = major
        self.minor = minor
    }

    /// `--no-daemon` existe desde la 0.156.
    var takesNoDaemon: Bool { (major, minor) >= (0, 156) }

    /// La del `codex` de ese PATH, o nil si no está o no contesta. Tarda centésimas, pero lanza un
    /// proceso: llamarla fuera del hilo principal.
    static func installed(path: String, runner: CommandRunning = ProcessCommandRunner()) -> CodexVersion? {
        guard let codex = which("codex", path: path) else { return nil }
        // Instalado con npm es un script que busca `node` en el PATH.
        let result = runner.run(codex, ["--version"], cwd: nil, environment: ["PATH": path], timeout: 3)
        return result.ok ? CodexVersion(output: result.output) : nil
    }
}
