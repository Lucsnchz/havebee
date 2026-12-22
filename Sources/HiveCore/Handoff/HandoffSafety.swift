import Foundation

/// Lo que llega de otra computadora (un paquete por iCloud o por la cuenta, un documento sincronizado) se
/// revisa antes de tocar el disco: ninguna ruta se sale de su carpeta, los ids tienen la forma esperada y los
/// remotos no esconden opciones de git. Aunque esté cifrado: lo pudo escribir una computadora que ya no es tuya.
extension Handoff {
    /// Una ruta relativa que no se sale de su carpeta: sin `/` al principio, sin partes vacías, `.` ni `..`,
    /// y sin caracteres de control.
    public static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 1024, !path.hasPrefix("/") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && part.utf8.count <= 255
                && !part.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        }
    }

    /// Un id de conversación del agente: se usa como nombre de archivo y como argumento del agente.
    public static func isSafeIdentifier(_ id: String) -> Bool {
        guard let first = id.unicodeScalars.first, id.utf8.count <= 128, asciiAlphanumerics.contains(first) else { return false }
        return id.unicodeScalars.allSatisfy(identifierCharacters.contains) && !id.contains("..")
    }

    /// Un remoto de git que se puede clonar sin sorpresas: nada que empiece con `-` (se leería como opción),
    /// ni transportes como `ext::`, que corren comandos.
    public static func isSafeRemote(_ remote: String) -> Bool {
        guard !remote.isEmpty, remote.utf8.count <= 2048, !remote.hasPrefix("-"), !remote.contains("::"),
              !remote.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return false }
        guard let range = remote.range(of: "://") else { return true }  // «git@host:repo» o una carpeta
        return ["https", "http", "ssh", "git", "file", "git+ssh", "ssh+git"].contains(remote[..<range.lowerBound].lowercased())
    }

    /// Uno que Havebee clona solo, sin que lo escribas: por https o ssh, que comprueban con quién hablan. Ni `http` y
    /// `git`, que se pueden cambiar en el camino, ni una carpeta de esta computadora. `allowsLocal`: para los tests.
    public static func isClonable(_ remote: String, allowsLocal: Bool = false) -> Bool {
        guard isSafeRemote(remote) else { return false }
        if allowsLocal { return true }
        if let range = remote.range(of: "://") {
            let host = remote[range.upperBound...].prefix { $0 != "/" }
            return ["https", "ssh", "git+ssh", "ssh+git"].contains(remote[..<range.lowerBound].lowercased())
                && !host.isEmpty && !host.hasPrefix("-") && !host.contains("@-")
        }
        // «usuario@servidor:ruta», como lo da GitHub. Un `:` después de una `/` ya es parte de una carpeta.
        let parts = remote.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty, !parts[0].contains("/") else { return false }
        let host = parts[0].split(separator: "@", omittingEmptySubsequences: false)
        return host.count == 2 && host.allSatisfy { !$0.isEmpty && !$0.hasPrefix("-") }
    }

    /// Una ruta absoluta dentro de la carpeta personal, sin `.` ni `..`.
    public static func isInside(_ path: String, home: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.hasPrefix("/"), !parts.contains(where: { $0 == "." || $0 == ".." }) else { return false }
        let root = home.hasSuffix("/") ? String(home.dropLast()) : home
        return !root.isEmpty && path.hasPrefix(root + "/")
    }

    /// Una carpeta donde Havebee puede crear un proyecto o un worktree que pidió otra computadora: en tu carpeta
    /// personal, y no en una donde un archivo cambia cómo se comporta otro programa (`~/.ssh`, `~/.config/git`,
    /// `~/Library/LaunchAgents`, `.git`). De las ocultas, solo donde Claude pone sus worktrees.
    public static func isProjectFolder(_ path: String, home: String) -> Bool {
        guard isInside(path, home: home) else { return false }
        let root = home.hasSuffix("/") ? String(home.dropLast()) : home
        var parts = path.dropFirst(root.count + 1).split(separator: "/").map { $0.lowercased() }
        guard let first = parts.first, first != "library" else { return false }
        if let claude = parts.firstIndex(of: ".claude"), claude > 0, parts.count > claude + 2, parts[claude + 1] == "worktrees" {
            parts.remove(at: claude)
        }
        return !parts.contains { $0.hasPrefix(".") }
    }

    /// Si un archivo de conversación va donde su agente guarda esa conversación, y no en otro lado de su carpeta: en
    /// `~/.codex` también está su configuración, y un `config.toml` ajeno corre programas.
    public static func belongs(_ path: String, to place: HandoffFile.Place, session: UUID, conversation: String?) -> Bool {
        guard isSafeRelativePath(path) else { return false }
        let parts = path.split(separator: "/").map(String.init)
        guard let first = parts.first, let last = parts.last else { return false }
        if place == .history {
            return parts.count == 1 && [".jsonl", ".md", ".full.jsonl", ".segments.json"].contains { last == session.uuidString + $0 }
        }
        guard let id = conversation?.lowercased(), !id.isEmpty else { return false }
        switch place {
        case .claude:
            return parts.count == 1 ? last.lowercased() == id + ".jsonl" : first.lowercased() == id
        case .codex:
            return ["sessions", "archived_sessions"].contains(first) && last.hasPrefix("rollout-") && last.lowercased().hasSuffix("-\(id).jsonl")
        case .grok:
            // La carpeta de la conversación, o su archivo: `sessions/<proyecto>/<id>…`.
            return first == "sessions" && parts.dropFirst().contains { $0.lowercased() == id || $0.lowercased().hasPrefix(id + ".") }
        case .history:
            return false
        }
    }

    /// `base` + `path`, solo si queda adentro también con los enlaces simbólicos resueltos.
    public static func inside(_ base: URL, _ path: String) throws -> URL {
        guard isSafeRelativePath(path) else { throw HandoffError(String(localized: "El paquete trae una ruta que no es válida: \(path.prefix(200))")) }
        let destination = base.appendingPathComponent(path)
        // La carpeta donde va, no el archivo: si el archivo es un enlace, la instalación lo corre a un costado.
        guard let root = canonicalPath(base), let parent = canonicalPath(destination.deletingLastPathComponent()),
              (parent + "/").hasPrefix(root == "/" ? "/" : root + "/") else {
            throw HandoffError(String(localized: "El paquete trae una ruta que se sale de \(base.path): \(path.prefix(200))"))
        }
        return destination
    }

    /// Revisa una sesión de un paquete antes de instalarla: rutas de sus archivos, id de la conversación y remotos.
    public static func validate(_ item: HandoffItem) throws {
        if let id = item.session.agentSessionId, !isSafeIdentifier(id) {
            throw HandoffError(String(localized: "El paquete trae un id de conversación que no es válido."))
        }
        for file in item.files where !isSafeRelativePath(file.stored)
            || !belongs(file.path, to: file.place, session: item.session.id, conversation: item.session.agentSessionId) {
            throw HandoffError(String(localized: "El paquete trae una ruta que no es válida: \(file.path.prefix(200))"))
        }
        if let bundle = item.code?.bundle, !isSafeRelativePath(bundle) {
            throw HandoffError(String(localized: "El paquete trae una ruta que no es válida: \(bundle.prefix(200))"))
        }
        if let remote = item.project.remotes.first(where: { !isSafeRemote($0) }) {
            throw HandoffError(String(localized: "El paquete trae un remoto de git que no es válido: \(remote.prefix(200))"))
        }
    }

    /// El agente con el que llega. «Continuar con otra IA» pasa una sesión solo entre las que retoman su conversación:
    /// otro cambio no lo hizo Havebee. Una segunda opinión tampoco puede llegar con uno que no tiene solo lectura.
    public static func validateAgent(_ item: HandoffItem, replacing mine: Session?) throws {
        let kind = item.session.kind
        if !kind.takesPrompt, mine?.start?.secondOpinionOf != nil || item.session.start?.secondOpinionOf != nil {
            throw HandoffError(String(localized: "Es una segunda opinión y el paquete la abre con \(kind.label), que no se puede dejar en solo lectura."))
        }
        if let mine, mine.kind != kind, !mine.kind.reportsConversation || !kind.reportsConversation {
            throw HandoffError(String(localized: "El paquete no es válido: esta sesión es de \(mine.kind.label) y llega como \(kind.label)."))
        }
    }

    /// La ruta real: la parte que existe con los enlaces resueltos (`realpath`) y el resto tal cual.
    static func canonicalPath(_ url: URL) -> String? {
        let fm = FileManager.default
        var existing = url.standardizedFileURL.path
        var rest: [String] = []
        // `attributesOfItem` no sigue enlaces: uno roto cuenta como existente, y `realpath` lo rechaza.
        while (try? fm.attributesOfItem(atPath: existing)) == nil {
            guard existing != "/" else { return nil }
            rest.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        guard let real = realpath(existing, nil) else { return nil }
        defer { free(real) }
        return rest.reduce(String(cString: real)) { ($0 as NSString).appendingPathComponent($1) }
    }

    private static let asciiAlphanumerics = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    private static let identifierCharacters = asciiAlphanumerics.union(CharacterSet(charactersIn: "-_."))
}
