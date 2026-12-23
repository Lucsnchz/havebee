import Foundation

/// La primera vez que Claude o Codex se abren en un proyecto preguntan si confiás en su carpeta, y no siguen hasta
/// que contestes. La respuesta la guardan ellos, para el repo entero: sus copias (worktrees) no vuelven a preguntar.
/// Havebee solo la lee, para avisarte antes de dejar una tarea sola. Nunca contesta por vos.
public enum FolderTrust {
    /// Si `kind` todavía lo va a preguntar en el repo de `path`. Ante la duda, no.
    public static func isPending(_ kind: SessionKind, in path: String, agents: AgentStorage, home: URL) -> Bool {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let paths = Set([path, resolved, "/private" + resolved])
        switch kind {
        case .claude:
            // Con `CLAUDE_CONFIG_DIR` está adentro de esa carpeta; si no, al lado de ~/.claude.
            let isUsual = agents.claudeConfigDir.standardizedFileURL == home.appendingPathComponent(".claude").standardizedFileURL
            let file = (isUsual ? home : agents.claudeConfigDir).appendingPathComponent(".claude.json")
            guard let data = try? Data(contentsOf: file), let root = JSONValue.parse(data)?.object else { return false }
            let trusted = (root["projects"]?.object ?? [:]).filter { $0.value["hasTrustDialogAccepted"] == .bool(true) }.keys
            // Vale también la confianza en una carpeta de más arriba.
            return !trusted.contains { folder in paths.contains { $0 == folder || $0.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/") } }
        case .codex:
            guard let text = try? String(contentsOf: agents.codexHome.appendingPathComponent("config.toml"), encoding: .utf8) else { return false }
            return !paths.contains { text.contains(TOML.string($0)) || text.contains("'\($0)'") }
        default:
            return false
        }
    }
}
