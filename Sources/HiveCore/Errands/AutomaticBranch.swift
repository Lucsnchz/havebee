import Foundation

/// La carpeta de un worktree nuevo y cómo se prepara.
public struct WorktreeRecipe: Sendable {
    public var sibling: String
    public var nested: String
    public var setup: ProjectScripts.Script?
    public var url: String?
    public var database: WorktreeDatabase?

    /// Bloquea: lee los archivos del proyecto. `certified`: la preparación le pone https en Herd.
    public init(projectPath: String, branch: String, location: WorktreeLocation, certified: Bool, herd: HerdSites?, ownDatabase: Bool) {
        sibling = GitParsing.worktreePath(for: branch, projectPath: projectPath, style: .sibling)
        nested = GitParsing.worktreePath(for: branch, projectPath: projectPath, style: .nested)
        let path = location == .sibling ? sibling : nested
        setup = ProjectScripts.resolve(projectPath: projectPath, folder: (path as NSString).lastPathComponent, mainHasCert: certified).setup
        guard setup?.origin == .suggested, LaravelWorktreeSetup.detects(projectPath) else { return }
        let plan = LaravelWorktreeSetup.make(projectPath: projectPath, worktreePath: path, herd: herd, ownDatabase: ownDatabase)
        setup = .init(command: plan.command, origin: .suggested)
        url = plan.url
        database = LaravelWorktreeSetup.readFile((projectPath as NSString).appendingPathComponent(".env")).flatMap {
            WorktreeDatabase.plan(env: $0, projectPath: projectPath, worktreePath: path)
        }
    }
}

/// Una rama nueva en su propia copia, sin preguntar nada: con lo que la hoja «Nueva rama» trae elegido.
public enum AutomaticBranch {
    /// Bloquea: lee git y los archivos del proyecto. `base` nil: la que elige `base(in:)`.
    public static func request(for title: String, suffix: String = "", project: Project, base: String?, head: String, home: URL,
                               ownDatabase: Bool, git: GitClient) -> NewBranchRequest {
        let path = project.path
        let name = name(for: title, suffix: suffix, taken: project.branches.map(\.name) + git.localBranches(path))
        let herd = HerdSites.parse(configRoot: HerdSites.defaultRoot(home: home))
        let isServed = herd?.servesParent(of: path) == true
        let hasCert = herd?.url(for: path)?.hasPrefix("https://") == true
        let location: WorktreeLocation = isServed ? .sibling : .nested
        let recipe = WorktreeRecipe(projectPath: path, branch: name, location: location,
                                    certified: ProjectScripts.securesWorktree(location: location, herdServesParent: isServed, mainHasCert: hasCert),
                                    herd: herd, ownDatabase: ownDatabase)
        let command = recipe.setup?.command ?? ""
        var url: String?
        if location == .sibling {
            url = recipe.url ?? herd.map {
                let secure = hasCert && command.contains("herd secure")
                return "\(secure ? "https" : "http")://\($0.host(forFolder: (recipe.sibling as NSString).lastPathComponent))"
            }
        }
        return NewBranchRequest(projectId: project.id, name: name, isNew: true, base: base ?? self.base(in: path, head: head, git: git), mode: .worktree,
                                location: location, copyIgnored: true, envAppURL: url, setupCommand: command.isEmpty ? nil : command,
                                automaticLaravelSetup: recipe.setup?.origin == .suggested && LaravelWorktreeSetup.detects(path),
                                herd: herd, ownDatabase: ownDatabase && recipe.database != nil)
    }

    /// De dónde sale: la rama principal del remoto, o la de esta computadora si tiene commits sin subir, que si no
    /// quedarían afuera.
    public static func base(in path: String, head: String, git: GitClient) -> String {
        let local = git.localBranches(path)
        guard let remote = git.defaultRemoteBranch(path), git.remoteBranches(path).contains(remote) else {
            return local.contains(head) ? head : (local.first ?? "")
        }
        let name = remote.split(separator: "/", maxSplits: 1).last.map(String.init) ?? remote
        return local.contains(name) && (git.commitsNotMerged(branch: name, into: remote, in: path) ?? 0) > 0 ? name : remote
    }

    static let maxLength = 40

    /// «Agregá validación de stock» → «agrega-validacion-de-stock».
    static func name(for title: String, suffix: String = "", taken: [String]) -> String {
        let plain = title.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
        while words.count > 1, words.joined(separator: "-").count > maxLength { words.removeLast() }
        let slug = String(words.joined(separator: "-").prefix(maxLength))
        let base = (slug.isEmpty ? String(localized: "tarea", comment: "Nombre de una rama") : slug) + suffix
        // El disco no distingue mayúsculas, y con «arreglos/uno» no puede haber una rama «arreglos».
        let used = taken.map { $0.lowercased() }
        func isFree(_ name: String) -> Bool { !used.contains { $0 == name || $0.hasPrefix(name + "/") } }
        return isFree(base) ? base : (2...).lazy.map { "\(base)-\($0)" }.first(where: isFree)!
    }
}
