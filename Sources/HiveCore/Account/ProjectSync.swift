import Foundation

/// Un proyecto como campos del documento que se sincroniza (`docs/specs/sincronizacion.md`, 4.3), y
/// de vuelta. Solo viaja lo que es igual en todas las computadoras: la carpeta del proyecto, los alias
/// de Herd, las bases propias y la preparación pendiente quedan en cada una.
///
/// Los campos:
/// - del proyecto: `name`, `remotes`, `folder` (la carpeta relativa a la personal, para clonarlo), `color`,
///   `icon`, `pinned`, `scratch`, `manualTabs` (ordenaste las pestañas a mano), `removed` y `merged` (el
///   proyecto en el que se juntó);
/// - `command/<id>/`: `name`, `command`, `order`, `removed`;
/// - `branch/<id>/`: `name`, `mode`, `color`, `worktree`, `order`, `removed`;
/// - `session/<id>/`: `branch`, `name`, `kind`, `created`, `conversation`, `message`, `active`, `archived`,
///   `autoNamed`, `handoffFrom`, `opinionOf` (de qué sesión da una segunda opinión: va en solo lectura), `home`,
///   `order`, `tab` (el lugar de su pestaña: vale solo con `manualTabs`), `removed`.
public enum ProjectSync {
    /// Lo que depende de cada computadora o no cambia: se escribe solo si todavía no está. Si no, dos
    /// computadoras con la misma rama en carpetas distintas (o el remoto por ssh y por https) se
    /// pisarían para siempre. Los remotos se escriben mientras no haya ninguno.
    public static func isSetOnce(_ key: String, _ current: JSONValue) -> Bool {
        if key == "remotes" { return !(current.array?.isEmpty ?? true) }
        return ["folder", "scratch"].contains(key) || ["/worktree", "/created", "/kind", "/mode", "/opinionOf"].contains { key.hasSuffix($0) }
    }

    /// Los campos de un proyecto local. `device`: el id de esta computadora en la cuenta.
    public static func values(of project: Project, remotes: [String], home: String, device: String) -> [String: JSONValue] {
        var values: [String: JSONValue] = [
            "name": .string(project.name),
            "remotes": .array(remotes.map(JSONValue.string)),
            "color": project.color.map { .string($0.rawValue) } ?? .null,
            "pinned": .bool(project.pinned),
            "scratch": .bool(project.isScratch),
            "folder": .string(relative(project.path, home: home)),
            // Deshacer un «Quitar» vuelve a escribirlo.
            "removed": false,
        ]
        if let icon = iconValue(project.icon, projectPath: project.path) { values["icon"] = icon }
        if ProjectTabs.hasManualOrder(project) { values["manualTabs"] = true }
        for (index, command) in project.commands.enumerated() {
            let prefix = "command/\(name(command.id))/"
            values[prefix + "name"] = .string(command.name)
            values[prefix + "command"] = .string(command.command)
            values[prefix + "order"] = .number(Double(index))
        }
        for (branchIndex, branch) in project.branches.enumerated() {
            let prefix = "branch/\(name(branch.id))/"
            values[prefix + "name"] = .string(branch.name)
            values[prefix + "mode"] = .string(branch.mode.rawValue)
            values[prefix + "color"] = branch.color.map { .string($0.rawValue) } ?? .null
            values[prefix + "worktree"] = branch.mode == .worktree ? branch.worktreePath.map { .string(relative($0, home: home)) } ?? .null : .null
            values[prefix + "order"] = .number(Double(branchIndex))
            for (index, session) in branch.sessions.enumerated() {
                let prefix = "session/\(name(session.id))/"
                values[prefix + "branch"] = .string(name(branch.id))
                values[prefix + "name"] = .string(session.name)
                values[prefix + "kind"] = .string(session.kind.rawValue)
                values[prefix + "created"] = date(session.createdAt)
                values[prefix + "conversation"] = session.agentSessionId.map(JSONValue.string) ?? .null
                values[prefix + "message"] = session.lastMessage.map(JSONValue.string) ?? .null
                values[prefix + "active"] = session.lastActivityAt.map(date) ?? .null
                values[prefix + "archived"] = session.archivedAt.map(date) ?? .null
                values[prefix + "autoNamed"] = session.autoNamed.map(JSONValue.bool) ?? .null
                values[prefix + "handoffFrom"] = session.handoffFrom.map { .string($0.rawValue) } ?? .null
                if let original = session.start?.secondOpinionOf { values[prefix + "opinionOf"] = .string(name(original)) }
                values[prefix + "home"] = .string(session.elsewhere ?? device)
                values[prefix + "order"] = .number(Double(index))
                if let tab = session.tabOrder { values[prefix + "tab"] = .number(tab) }
            }
        }
        return values
    }

    /// Si volviste al orden por rama: en el documento las pestañas están ordenadas a mano y acá ya no. Va aparte
    /// de `values` porque hay que mirar el documento: una computadora que nunca las ordenó no cambia nada.
    ///
    /// Los números quedan escritos, pero sin `manualTabs` no valen. Borrarlos uno por uno no alcanza: una sesión
    /// creada mientras tanto en otra computadora llega con el suyo, y quedaría primera y sola.
    public static func tabsReset(of project: Project, in document: [String: JSONValue]) -> [String: JSONValue] {
        guard hasManualTabs(document), !ProjectTabs.hasManualOrder(project),
              project.allSessions.contains(where: { tab(of: $0, in: document) != nil }) else { return [:] }
        return ["manualTabs": false]
    }

    /// El proyecto con los lugares de las pestañas que dicen los campos, y nada más.
    public static func applyTabs(_ values: [String: JSONValue], to project: Project) -> Project {
        let manual = hasManualTabs(values)
        var project = project
        for b in project.branches.indices {
            for s in project.branches[b].sessions.indices {
                let session = project.branches[b].sessions[s]
                project.branches[b].sessions[s].tabOrder = manual ? tab(of: session, in: values) ?? session.tabOrder : nil
            }
        }
        return project
    }

    /// El proyecto con las segundas opiniones que dicen los campos, y nada más.
    public static func applyOpinions(_ values: [String: JSONValue], to project: Project) -> Project {
        var project = project
        for b in project.branches.indices {
            for s in project.branches[b].sessions.indices { applyOpinion(values, to: &project.branches[b].sessions[s]) }
        }
        return project
    }

    /// Solo suma la restricción: que el campo falte no se la saca a una sesión que ya la tiene, y uno que no se
    /// entiende también la pone.
    private static func applyOpinion(_ values: [String: JSONValue], to session: inout Session) {
        guard session.start?.secondOpinionOf == nil, let original = values["session/\(name(session.id))/opinionOf"] else { return }
        var start = session.start ?? SessionStart()
        start.secondOpinionOf = original.string.flatMap(UUID.init(uuidString:)) ?? SessionStart.unknownOriginal
        start.permissions = .readOnly
        session.start = start
    }

    private static func hasManualTabs(_ values: [String: JSONValue]) -> Bool { values["manualTabs"] == .bool(true) }

    private static func tab(of session: Session, in values: [String: JSONValue]) -> Double? {
        number(values["session/\(name(session.id))/tab"])
    }

    /// Las cosas (comandos, ramas y sesiones) que hay en unos campos, sin las borradas: `session/<id>/`. Solo con el
    /// id como lo escribe Havebee: con otras mayúsculas sería la misma cosa dos veces.
    public static func entities(in values: [String: JSONValue]) -> Set<String> {
        var found: Set<String> = []
        var removed: Set<String> = []
        for (key, value) in values {
            let parts = key.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 3, ["command", "branch", "session"].contains(parts[0]), isPlainId(String(parts[1])) else { continue }
            let prefix = "\(parts[0])/\(parts[1])/"
            found.insert(prefix)
            if parts[2] == "removed", value == .bool(true) { removed.insert(prefix) }
        }
        return found.subtracting(removed)
    }

    /// Un id tal como lo escribe `name`.
    public static func isPlainId(_ text: String) -> Bool { UUID(uuidString: text).map(name) == text }

    /// Los campos que marcan como borradas esas cosas (`session/<id>/` → `session/<id>/removed` = true).
    public static func removals(_ gone: Set<String>) -> [String: JSONValue] {
        Dictionary(uniqueKeysWithValues: gone.map { ($0 + "removed", JSONValue.bool(true)) })
    }

    /// El proyecto sin lo que ya está en otros: una rama, sesión o comando es de un solo proyecto, y dos con el mismo
    /// id no se pueden mostrar. Lo de `local` se queda.
    public static func withoutRepeated(_ project: Project, local: Project?, others: [Project]) -> Project {
        func ids(_ projects: [Project]) -> Set<UUID> {
            Set(projects.flatMap { $0.branches.map(\.id) + $0.allSessions.map(\.id) + $0.commands.map(\.id) })
        }
        let taken = ids(others).subtracting(local.map { ids([$0]) } ?? [])
        guard !taken.isEmpty else { return project }
        var project = project
        project.commands.removeAll { taken.contains($0.id) }
        project.branches.removeAll { taken.contains($0.id) }
        for index in project.branches.indices { project.branches[index].sessions.removeAll { taken.contains($0.id) } }
        return project
    }

    /// El proyecto de esta computadora según los campos. Lo de cada computadora sale de `local`; un
    /// proyecto nuevo va en `path`. Nil si el proyecto se borró.
    public static func apply(_ values: [String: JSONValue], to local: Project?, id: UUID, path: String, home: String,
                             device: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Project? {
        if values["removed"] == .bool(true) { return nil }
        var project = local ?? Project(id: id, name: values["name"]?.string ?? "", path: path)
        project.id = id
        if let name = values["name"]?.string, !name.isEmpty { project.name = name }
        if let color = values["color"] { project.color = color.string.flatMap(TintColor.init(rawValue:)) }
        if let icon = values["icon"] { project.icon = self.icon(from: icon, projectPath: project.path) }
        if case .bool(let pinned)? = values["pinned"] { project.pinned = pinned }
        if local == nil, case .bool(let scratch)? = values["scratch"] { project.isScratch = scratch }
        let live = entities(in: values)
        func ids(_ kind: String) -> [String] {
            live.filter { $0.hasPrefix(kind + "/") }.map { String($0.dropFirst(kind.count + 1).dropLast()) }
        }
        func order(_ prefix: String) -> Double { number(values[prefix + "order"]) ?? .infinity }
        func sorted(_ items: [String], _ kind: String) -> [String] {
            items.sorted { (order("\(kind)/\($0)/"), $0) < (order("\(kind)/\($1)/"), $1) }
        }

        // Comandos.
        let localCommands = Dictionary(project.commands.map { (name($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        var commands = sorted(ids("command"), "command").compactMap { key -> ProjectCommand? in
            guard let uuid = UUID(uuidString: key) else { return nil }
            let prefix = "command/\(key)/"
            var command = localCommands[key] ?? ProjectCommand(id: uuid, name: "", command: "")
            if let name = values[prefix + "name"]?.string { command.name = name }
            if let text = values[prefix + "command"]?.string { command.command = text }
            return command
        }
        commands += project.commands.filter { values["command/\(name($0.id))/name"] == nil }
        project.commands = commands

        // Ramas y sesiones.
        let localBranches = Dictionary(project.branches.map { (name($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        let localSessions = Dictionary(project.branches.flatMap(\.sessions).map { (name($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        let sessionIds = ids("session")
        var branches = sorted(ids("branch"), "branch").compactMap { key -> Branch? in
            guard let uuid = UUID(uuidString: key) else { return nil }
            let prefix = "branch/\(key)/"
            let mode = values[prefix + "mode"]?.string.flatMap(BranchMode.init(rawValue:)) ?? .main
            var branch = localBranches[key] ?? Branch(id: uuid, name: "", mode: mode)
            if let name = values[prefix + "name"]?.string { branch.name = name }
            if let color = values[prefix + "color"] { branch.color = color.string.flatMap(TintColor.init(rawValue:)) }
            if localBranches[key] == nil, mode == .worktree, let folder = values[prefix + "worktree"]?.string {
                let path = absolute(folder, home: home)
                branch.worktreePath = path
                // Una ruta con `..` no la escribió Havebee: no se usa, como una carpeta que acá no está.
                let plain = path.hasPrefix("/") && !path.split(separator: "/").contains { $0 == "." || $0 == ".." }
                branch.absent = plain && exists(path) ? nil : true
            }
            let mine = sorted(sessionIds.filter { values["session/\($0)/branch"]?.string == key }, "session")
            var sessions = mine.compactMap { session(key: $0, values: values, local: localSessions[$0], device: device) }
            // Lo de acá que todavía no está en los campos (recién creado) se conserva.
            sessions += branch.sessions.filter { values["session/\(name($0.id))/branch"] == nil }
            branch.sessions = sessions
            return branch
        }
        branches += project.branches.filter { values["branch/\(name($0.id))/name"] == nil }
        project.branches = branches
        return applyTabs(values, to: project)
    }

    // MARK: - Juntar dos instalaciones (D-S3)

    /// Con qué se reconoce el mismo proyecto en dos computadoras: sus remotos, o «Terminales».
    public static func matchKeys(_ values: [String: JSONValue]) -> Set<String> {
        if values["scratch"] == .bool(true) { return ["scratch"] }
        return Set((values["remotes"]?.stringArray ?? []).map(Handoff.normalizedRemote).filter { !$0.isEmpty })
    }

    /// Cuál queda de dos proyectos del mismo repo: el de id menor, así todas eligen el mismo.
    public static func keeps(_ a: UUID, over b: UUID) -> Bool { name(a) < name(b) }

    /// Lo que hay que escribir en `target` para sumarle `source`, del mismo repo: las ramas del mismo
    /// nombre y modo quedan como una, con las sesiones de las dos; lo demás se suma con su id. Del
    /// proyecto (nombre, color…) queda lo de `target`, salvo lo que no tenga.
    public static func fold(_ source: [String: JSONValue], into target: [String: JSONValue]) -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for key in ["name", "remotes", "folder", "color", "icon", "pinned", "scratch"] where target[key] == nil {
            if let value = source[key] { result[key] = value }
        }
        let live = entities(in: source)
        let map = branchMap(from: source, to: target)
        // Lo que se suma va después de lo que ya estaba, con números seguidos (las sesiones, en su rama).
        func group(_ prefix: String, in values: [String: JSONValue], map: [String: String] = [:]) -> String {
            guard prefix.hasPrefix("session/") else { return String(prefix.split(separator: "/")[0]) }
            let branch = values[prefix + "branch"]?.string ?? ""
            return "session/" + (map[branch] ?? branch)
        }
        var next: [String: Double] = [:]
        for prefix in entities(in: target) {
            let key = group(prefix, in: target)
            next[key] = max(next[key] ?? 0, (number(target[prefix + "order"]) ?? 0) + 1)
        }
        func text(_ prefix: String, in values: [String: JSONValue]) -> String {
            "\(values[prefix + "name"]?.string ?? "")\u{0}\(values[prefix + "command"]?.string ?? "")"
        }
        let targetLive = entities(in: target)
        let targetCommands = Set(targetLive.filter { $0.hasPrefix("command/") }.map { text($0, in: target) })
        let added = live.filter { prefix in
            // Lo que ya está en los dos con el mismo id (una sesión que pasó de una a otra) queda como está.
            if targetLive.contains(prefix) { return false }
            if prefix.hasPrefix("branch/") { return map[String(prefix.dropFirst("branch/".count).dropLast())] == nil }
            if prefix.hasPrefix("command/") { return !targetCommands.contains(text(prefix, in: source)) }
            return true
        }
        var orders: [String: Double] = [:]
        for prefix in added.sorted(by: { (number(source[$0 + "order"]) ?? 0, $0) < (number(source[$1 + "order"]) ?? 0, $1) }) {
            let key = group(prefix, in: source, map: map)
            orders[prefix] = next[key] ?? 0
            next[key] = (next[key] ?? 0) + 1
        }
        for (key, value) in source {
            let parts = key.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            let prefix = "\(parts[0])/\(parts[1])/"
            guard added.contains(prefix) else { continue }
            var value = value
            if parts[2] == "order", let order = orders[prefix] { value = .number(order) }
            if parts[0] == "session", parts[2] == "branch", let branch = value.string, let mapped = map[branch] {
                result[key] = .string(mapped)
            } else {
                result[key] = value
            }
        }
        // Las pestañas: si las del que queda están ordenadas a mano, las que se suman van al final, en el orden
        // que tenían. Si no, van por rama, como las suyas.
        guard hasManualTabs(target) else { return result }
        let last = targetLive.compactMap { number(target[$0 + "tab"]) }.max() ?? -1
        func place(_ prefix: String) -> (Double, Double, Double, String) {
            let branch = "branch/\(source[prefix + "branch"]?.string ?? "")/"
            return (hasManualTabs(source) ? number(source[prefix + "tab"]) ?? .infinity : .infinity,
                    number(source[branch + "order"]) ?? .infinity, number(source[prefix + "order"]) ?? .infinity, prefix)
        }
        let loose = live.filter { $0.hasPrefix("session/") && number(target[$0 + "tab"]) == nil }.sorted { place($0) < place($1) }
        for (index, prefix) in loose.enumerated() { result[prefix + "tab"] = .number(last + 1 + Double(index)) }
        return result
    }

    /// Las ramas de `source` que ya están en `target` con el mismo nombre y modo: id de una → id de la otra.
    public static func branchMap(from source: [String: JSONValue], to target: [String: JSONValue]) -> [String: String] {
        let targetLive = entities(in: target)
        var byName: [String: String] = [:]
        for prefix in targetLive where prefix.hasPrefix("branch/") {
            let id = String(prefix.dropFirst("branch/".count).dropLast())
            let key = "\(target[prefix + "mode"]?.string ?? "")\u{0}\(target[prefix + "name"]?.string ?? "")"
            if byName[key].map({ id < $0 }) ?? true { byName[key] = id }
        }
        var map: [String: String] = [:]
        for prefix in entities(in: source) where prefix.hasPrefix("branch/") {
            let id = String(prefix.dropFirst("branch/".count).dropLast())
            guard !targetLive.contains(prefix) else { continue }
            let key = "\(source[prefix + "mode"]?.string ?? "")\u{0}\(source[prefix + "name"]?.string ?? "")"
            if let other = byName[key] { map[id] = other }
        }
        return map
    }

    /// El proyecto local con el id del proyecto en el que se juntó, y sus ramas con los ids de las
    /// ramas iguales de allá (`branchMap`). Lo de esta computadora (carpetas, alias) se conserva.
    public static func adopt(_ local: Project, into id: UUID, target: [String: JSONValue], home: String, device: String) -> Project {
        var project = local
        project.id = id
        let mine = values(of: local, remotes: [], home: home, device: device)
        let map = branchMap(from: mine, to: target)
        var used = Set(project.branches.map { name($0.id) })
        for i in project.branches.indices {
            guard let other = map[name(project.branches[i].id)], !used.contains(other), let uuid = UUID(uuidString: other) else { continue }
            used.insert(other)
            project.branches[i].id = uuid
        }
        // Los comandos iguales (mismo nombre y comando) también quedan como uno.
        let live = entities(in: target)
        var commands: [String: String] = [:]
        for prefix in live where prefix.hasPrefix("command/") {
            let text = "\(target[prefix + "name"]?.string ?? "")\u{0}\(target[prefix + "command"]?.string ?? "")"
            let id = String(prefix.dropFirst("command/".count).dropLast())
            if commands[text].map({ id < $0 }) ?? true { commands[text] = id }
        }
        var usedCommands = Set(project.commands.map { name($0.id) })
        for i in project.commands.indices where !live.contains("command/\(name(project.commands[i].id))/") {
            let text = "\(project.commands[i].name)\u{0}\(project.commands[i].command)"
            guard let other = commands[text], !usedCommands.contains(other), let uuid = UUID(uuidString: other) else { continue }
            usedCommands.insert(other)
            project.commands[i].id = uuid
        }
        return project
    }

    // MARK: - Por dentro

    static func session(key: String, values: [String: JSONValue], local: Session?, device: String) -> Session? {
        let prefix = "session/\(key)/"
        // Un tipo que esta versión no conoce no se muestra (ni se borra: nunca estuvo acá).
        guard let uuid = UUID(uuidString: key),
              let kind = local?.kind ?? values[prefix + "kind"]?.string.flatMap(SessionKind.init(rawValue:)) else { return nil }
        var session = local ?? Session(id: uuid, name: "", kind: kind, createdAt: date(values[prefix + "created"]) ?? Date())
        if let name = values[prefix + "name"]?.string { session.name = name }
        // El id va a nombres de archivo y a los argumentos del agente: uno raro se ignora.
        if let value = values[prefix + "conversation"], value.string.map(Handoff.isSafeIdentifier) != false {
            session.agentSessionId = value.string
        }
        if let value = values[prefix + "message"] { session.lastMessage = value.string }
        if let value = values[prefix + "active"] { session.lastActivityAt = date(value) }
        if let value = values[prefix + "archived"] { session.archivedAt = date(value) }
        if let value = values[prefix + "autoNamed"] { session.autoNamed = if case .bool(let named) = value { named } else { nil } }
        if let value = values[prefix + "handoffFrom"] { session.handoffFrom = value.string.flatMap(SessionKind.init(rawValue:)) }
        applyOpinion(values, to: &session)
        if let home = values[prefix + "home"]?.string { session.elsewhere = home == device ? nil : home }
        if session.elsewhere != nil { session.keepPromptAsDraft() }
        return session
    }

    /// Una ruta dentro de tu carpeta personal va como `~/…`, así sirve en otra computadora con otro usuario.
    public static func relative(_ path: String, home: String) -> String {
        let home = home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~/" + path.dropFirst(home.count + 1) : path
    }

    public static func absolute(_ path: String, home: String) -> String {
        if path == "~" { return home }
        return path.hasPrefix("~/") ? (home as NSString).appendingPathComponent(String(path.dropFirst(2))) : path
    }

    /// El ícono, salvo una imagen elegida a mano que no está en el repo (su archivo no está en las otras).
    static func iconValue(_ icon: ProjectIcon?, projectPath: String) -> JSONValue? {
        switch icon {
        case nil: return .null
        case .initials: return ["type": "initials"]
        case .symbol(let name): return ["type": "symbol", "value": .string(name)]
        case .emoji(let emoji): return ["type": "emoji", "value": .string(emoji)]
        case .image(let path):
            let root = projectPath.hasSuffix("/") ? projectPath : projectPath + "/"
            guard path.hasPrefix(root) else { return nil }
            return ["type": "repo", "value": .string(String(path.dropFirst(root.count)))]
        }
    }

    static func icon(from value: JSONValue, projectPath: String) -> ProjectIcon? {
        guard let type = value["type"]?.string else { return nil }
        let text = value["value"]?.string ?? ""
        switch type {
        case "initials": return .initials
        case "symbol": return .symbol(text)
        case "emoji": return .emoji(text)
        case "repo" where !text.contains(".."): return .image((projectPath as NSString).appendingPathComponent(text))
        default: return nil
        }
    }

    static func date(_ date: Date) -> JSONValue { .number(date.timeIntervalSince1970) }

    static func date(_ value: JSONValue?) -> Date? { number(value).map(Date.init(timeIntervalSince1970:)) }

    static func number(_ value: JSONValue?) -> Double? {
        if case .number(let number)? = value { return number }
        return nil
    }

    static func name(_ id: UUID) -> String { id.uuidString.lowercased() }
}
