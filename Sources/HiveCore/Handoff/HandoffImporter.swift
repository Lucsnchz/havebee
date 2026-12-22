import Foundation

/// Trae a esta Mac una sesión de un paquete: ubica (o clona) el repo, deja la rama y la carpeta como
/// estaban en el otro dispositivo y pone la conversación donde la busca el agente. Bloquea: correrlo fuera
/// del hilo principal.
public struct HandoffImporter: Sendable {
    public var agents: AgentStorage
    public var historyDir: URL
    /// Lo que había en esta Mac y se reemplazó (conversaciones e historial): se guarda dos semanas.
    public var backupsDir: URL
    /// Carpeta local para archivos de paso.
    public var workDir: URL
    public var git: GitCLI
    public var home: String
    /// Clonar también de una carpeta de esta computadora (ver `Handoff.isClonable`).
    public var allowsLocalRemotes = false

    public init(agents: AgentStorage, historyDir: URL, backupsDir: URL, workDir: URL, git: GitCLI = GitCLI(), home: String) {
        self.agents = agents
        self.historyDir = historyDir
        self.backupsDir = backupsDir
        self.workDir = workDir
        self.git = git
        self.home = home
    }

    // MARK: - Dónde va

    /// Dónde está (o va) el repo de una sesión.
    public enum Repository: Sendable, Equatable {
        /// La carpeta personal (el proyecto «Terminales»).
        case scratch(String)
        /// Un proyecto que ya está en Havebee.
        case known(projectId: UUID, path: String)
        /// El repo está en disco pero no en Havebee.
        case folder(String)
        /// No está: se clona del remoto (sin remoto, se arma con lo que trae el paquete).
        case clone(url: String?, path: String)
    }

    public struct KnownProject: Sendable, Equatable {
        public var id: UUID
        public var path: String
        public var isScratch: Bool
        /// Remotos normalizados (ver `Handoff.normalizedRemote`).
        public var remotes: Set<String>

        public init(id: UUID, path: String, isScratch: Bool, remotes: Set<String>) {
            self.id = id
            self.path = path
            self.isScratch = isScratch
            self.remotes = remotes
        }
    }

    /// Los proyectos de Havebee con sus remotos (lee git).
    public func knownProjects(_ projects: [Project]) -> [KnownProject] {
        projects.map { project in
            KnownProject(id: project.id, path: project.path, isScratch: project.isScratch,
                         remotes: project.isScratch ? [] : remotes(in: project.path))
        }
    }

    func remotes(in directory: String) -> Set<String> {
        guard FileManager.default.fileExists(atPath: directory) else { return [] }
        let exporter = HandoffExporter(agents: agents, historyDir: historyDir, git: git, workDir: workDir)
        return Set(exporter.remoteURLs(in: directory).map(Handoff.normalizedRemote))
    }

    /// Decide dónde va el repo: el proyecto de Havebee con el mismo remoto (o en la misma carpeta), la
    /// misma carpeta si ya está en disco, o clonarlo ahí. Si esa carpeta existe y es otra cosa, no la toca.
    public func locate(_ item: HandoffItem, from machine: HandoffMachine, known: [KnownProject]) throws -> Repository {
        if item.project.isScratch { return .scratch(known.first(where: \.isScratch)?.path ?? home) }
        let mapped = Handoff.mapPath(item.project.path, fromHome: machine.home, toHome: home)
        let remotes = Set(item.project.remotes.map(Handoff.normalizedRemote))
        let repos = known.filter { !$0.isScratch }
        if let same = repos.first(where: { samePath($0.path, mapped) && (remotes.isEmpty || !remotes.isDisjoint(with: $0.remotes)) }) {
            return .known(projectId: same.id, path: same.path)
        }
        if !remotes.isEmpty {
            let matches = repos.filter { !remotes.isDisjoint(with: $0.remotes) }
            let folder = (item.project.path as NSString).lastPathComponent
            if let match = matches.first(where: { ($0.path as NSString).lastPathComponent == folder }) ?? matches.first {
                return .known(projectId: match.id, path: match.path)
            }
        }
        // Una carpeta que no es un proyecto de Havebee solo se usa (o se crea) dentro de tu carpeta personal.
        guard Handoff.isProjectFolder(mapped, home: home) else {
            throw HandoffError(String(localized: "«\(item.project.name)» iría en \(mapped), que no es un lugar para proyectos. Agregá el proyecto a Havebee y volvé a intentar."))
        }
        guard FileManager.default.fileExists(atPath: mapped) else {
            return .clone(url: item.project.remotes.first, path: mapped)
        }
        if git.topLevel(mapped).map({ samePath($0, mapped) }) == true,
           remotes.isEmpty || !remotes.isDisjoint(with: self.remotes(in: mapped)) {
            return .folder(mapped)
        }
        throw HandoffError(String(localized: "Ya hay una carpeta \(mapped) que no es el repo de «\(item.project.name)». Movela, o agregá el proyecto a Havebee, y volvé a intentar."))
    }

    // MARK: - Traer

    /// Lo que decidió Havebee para una sesión antes de traerla.
    public struct Placement: Sendable {
        public var repository: Repository
        /// El proyecto de Havebee, si ya estaba (para crear el worktree con sus reglas).
        public var project: Project?
        /// Carpetas con sesiones o comandos corriendo en Havebee: no se tocan.
        public var busyDirectories: [String]
        /// Si esta sesión ya estaba acá y la habías mandado: cómo quedó la carpeta al mandarla.
        public var sentTree: String?
        public var worktree: WorktreeOptions

        public init(repository: Repository, project: Project? = nil, busyDirectories: [String] = [], sentTree: String? = nil,
                    worktree: WorktreeOptions = WorktreeOptions()) {
            self.repository = repository
            self.project = project
            self.busyDirectories = busyDirectories
            self.sentTree = sentTree
            self.worktree = worktree
        }
    }

    /// Cómo crear un worktree que falta (como «Nueva rama» con sus opciones de siempre).
    public struct WorktreeOptions: Sendable {
        public var copyIgnored: Bool
        public var automaticLaravelSetup: Bool
        public var herd: HerdSites?
        public var ownDatabase: Bool

        public init(copyIgnored: Bool = true, automaticLaravelSetup: Bool = true, herd: HerdSites? = nil, ownDatabase: Bool = false) {
            self.copyIgnored = copyIgnored
            self.automaticLaravelSetup = automaticLaravelSetup
            self.herd = herd
            self.ownDatabase = ownDatabase
        }
    }

    public struct Imported: Sendable {
        public var projectPath: String
        /// Nombre, modo y carpeta (sin sesiones); con la preparación pendiente si el worktree es nuevo.
        public var branch: Branch
        public var copiedFiles: [String]
        public var directory: String
        /// La rama que quedó en la carpeta principal, si cambió.
        public var mainHead: String?
        /// Lo que conviene contarte (un clon nuevo, cambios guardados en un stash).
        public var notes: [String]
    }

    public func importItem(_ item: HandoffItem, from package: URL, placement: Placement,
                           progress: @Sendable (String) -> Void = { _ in }) throws -> Imported {
        try Handoff.validate(item)
        let folder = package.appendingPathComponent(item.session.id.uuidString, isDirectory: true)
        var notes: [String] = []
        let repo: String
        switch placement.repository {
        case .scratch(let path):
            try install(item, from: folder, directory: path)
            return Imported(projectPath: path, branch: Branch(name: item.branch.name, mode: .main), copiedFiles: [],
                            directory: path, mainHead: nil, notes: [])
        case .known(_, let path), .folder(let path):
            repo = path
        case .clone(let url, let path):
            progress(String(localized: "Clonando «\(item.project.name)»…"))
            try clone(url, into: path)
            notes.append(String(localized: "Cloné «\(item.project.name)» en \(tilde(path)). Falta su entorno: .env, dependencias y base de datos."))
            repo = path
        }
        guard let code = item.code else {
            try install(item, from: folder, directory: repo)
            return Imported(projectPath: repo, branch: Branch(name: item.branch.name, mode: .main), copiedFiles: [],
                            directory: repo, mainHead: nil, notes: notes)
        }
        progress(String(localized: "Trayendo el código de «\(item.session.name)»…"))
        var placed = try placeCode(code, item: item, folder: folder, repo: repo, placement: placement, notes: &notes)
        progress(String(localized: "Trayendo la conversación de «\(item.session.name)»…"))
        try install(item, from: folder, directory: placed.directory)
        placed.notes = notes
        return placed
    }

    /// «Seguir igual»: sin la otra computadora, la rama queda en lo último que haya acá o en el remoto (lo
    /// más adelantado de los dos). Si se separaron, el importador avisa que hay que juntarlas.
    public func codeFromRepository(branch name: String, repo: String) throws -> HandoffCode {
        _ = git.run(["fetch", "--all", "--quiet"], in: repo, timeout: git.networkTimeout, network: true)
        let local = git.revision("refs/heads/\(name)", in: repo)
        let remotes = git.run(["for-each-ref", "--format=%(refname:short)", "refs/remotes/"], in: repo).output
            .split(separator: "\n").map(String.init).filter { $0.hasSuffix("/\(name)") && !$0.hasSuffix("/HEAD") }
        let upstream = remotes.first { $0.hasPrefix("origin/") } ?? remotes.first
        let remote = upstream.flatMap { git.revision("refs/remotes/\($0)", in: repo) }
        let head: String
        switch (local, remote) {
        case let (local?, remote?): head = isAncestor(remote, of: local, in: repo) ? local : remote
        case let (local?, nil): head = local
        case let (nil, remote?): head = remote
        case (nil, nil):
            throw HandoffError(String(localized: "La rama «\(name)» no está en esta computadora ni en el remoto. Hacé git push en la otra computadora, o esperá a que se prenda y tocá «Seguir acá»."))
        }
        return HandoffCode(branch: name, head: head, snapshot: nil, tree: "", upstream: upstream, bundle: nil, bundleSize: nil,
                           changedFiles: 0, unpushedCommits: 0)
    }

    func clone(_ url: String?, into path: String) throws {
        let parent = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        if let url {
            guard Handoff.isClonable(url, allowsLocal: allowsLocalRemotes) else {
                throw HandoffError(String(localized: "No clono \(url): clono solo por https o ssh. Cloná el repo vos, agregalo a Havebee y volvé a intentar."))
            }
            let r = git.run(["clone", "--quiet", "--", url, path], in: parent, timeout: 3600, network: true)
            guard r.ok else { throw HandoffError(String(localized: "No pude clonar \(url): \(r.errorMessage)")) }
        } else {
            let r = git.run(["init", "--quiet", path], in: parent)
            guard r.ok else { throw HandoffError(String(localized: "No pude crear el repo en \(path): \(r.errorMessage)")) }
        }
    }

    /// Deja la rama en el commit del otro dispositivo (solo hacia adelante: nunca pisa commits de esta) y la
    /// carpeta con sus cambios sin commitear.
    func placeCode(_ code: HandoffCode, item: HandoffItem, folder: URL, repo: String, placement: Placement,
                   notes: inout [String]) throws -> Imported {
        let ref = "refs/havebee/handoff/\(item.session.id.uuidString)"
        if let bundle = code.bundle {
            let file = try Handoff.inside(folder, bundle).path
            var verify = git.run(["bundle", "verify", "--quiet", file], in: repo, timeout: 600)
            if !verify.ok {
                _ = git.run(["fetch", "--all", "--quiet"], in: repo, timeout: git.networkTimeout, network: true)
                verify = git.run(["bundle", "verify", "--quiet", file], in: repo, timeout: 600)
            }
            guard verify.ok else {
                throw HandoffError(String(localized: "Faltan commits que el otro dispositivo tenía en el remoto. Revisá que esta Mac pueda bajar del remoto (o hacé git push allá) y volvé a intentar.\n\n\(verify.errorMessage)"))
            }
            let fetch = git.run(["fetch", "--quiet", file, "+\(ref):\(ref)"], in: repo, timeout: 900)
            guard fetch.ok else { throw HandoffError(String(localized: "No pude leer el código del paquete: \(fetch.errorMessage)")) }
        }
        if !hasCommit(code.head, in: repo) {
            _ = git.run(["fetch", "--all", "--quiet"], in: repo, timeout: git.networkTimeout, network: true)
            guard hasCommit(code.head, in: repo) else {
                throw HandoffError(String(localized: "No encontré el commit \(code.head.prefix(10)) en el remoto. Hacé git push en el otro dispositivo y volvé a intentar."))
            }
        }
        if let snapshot = code.snapshot, !hasCommit(snapshot, in: repo) {
            throw HandoffError(String(localized: "El paquete llegó incompleto: faltan los cambios sin commitear."))
        }

        let name = code.branch ?? item.branch.name
        let tip = git.revision("refs/heads/\(name)", in: repo)
        if let tip, tip != code.head, !isAncestor(tip, of: code.head, in: repo) {
            throw HandoffError(String(localized: "La rama «\(name)» tiene commits en esta Mac que no están en la otra. Juntalas con git y volvé a intentar."))
        }
        var branch: Branch
        var copied: [String] = []
        var mainHead: String?
        let directory: String
        if let tree = git.worktrees(repo).first(where: { $0.branch == name && !$0.isPrunable }) {
            // La rama ya está en una carpeta: se actualiza ahí.
            directory = tree.path
            try clearForImport(directory, item: item, placement: placement, notes: &notes)
            if tip != code.head {
                let merge = git.run(["merge", "--ff-only", "--quiet", code.head], in: directory)
                guard merge.ok else { throw HandoffError(String(localized: "No pude adelantar «\(name)»: \(merge.errorMessage)")) }
            }
            branch = samePath(directory, repo) ? Branch(name: name, mode: .main) : Branch(name: name, mode: .worktree, worktreePath: directory)
        } else {
            let update = tip == nil ? git.run(["branch", "--", name, code.head], in: repo)
                                    : git.run(["branch", "-f", "--", name, code.head], in: repo)
            guard update.ok else { throw HandoffError(String(localized: "No pude preparar la rama «\(name)»: \(update.errorMessage)")) }
            if tip == nil, let upstream = code.upstream, git.revision("refs/remotes/\(upstream)", in: repo) != nil {
                git.run(["branch", "--set-upstream-to=\(upstream)", "--", name], in: repo)
            }
            if item.branch.mode == .main {
                directory = repo
                try clearForImport(directory, item: item, placement: placement, notes: &notes)
                let checkout = git.checkout(name, in: repo)
                guard checkout.ok else { throw HandoffError(String(localized: "No pude pasar la carpeta principal a «\(name)»: \(checkout.errorMessage)")) }
                mainHead = name
                branch = Branch(name: name, mode: .main)
            } else {
                let prepared = try createWorktree(name, item: item, repo: repo, placement: placement)
                directory = prepared.branch.worktreePath ?? repo
                copied = prepared.copiedFiles
                branch = prepared.branch
                branch.setupCommand = prepared.setupCommand
            }
        }
        if let snapshot = code.snapshot { try applySnapshot(from: code.head, to: snapshot, in: directory) }
        git.run(["update-ref", "-d", ref], in: repo)
        return Imported(projectPath: repo, branch: branch, copiedFiles: copied, directory: directory, mainHead: mainHead, notes: notes)
    }

    /// Un worktree nuevo para la rama, en la misma ubicación relativa que tenía en el otro dispositivo.
    func createWorktree(_ name: String, item: HandoffItem, repo: String, placement: Placement) throws -> PreparedBranch {
        let sourceParent = (item.project.path as NSString).deletingLastPathComponent
        let targetParent = (repo as NSString).deletingLastPathComponent
        let source = item.branch.worktreePath ?? ""
        let sibling = (source as NSString).deletingLastPathComponent == sourceParent
        // Si no es un lugar para un worktree, va donde Havebee pone los suyos.
        let path = source.hasPrefix(sourceParent + "/") ? Handoff.mapPath(source, fromHome: sourceParent, toHome: targetParent) : nil
        let safe = path.flatMap { path in
            Handoff.isProjectFolder(path, home: home) || (path.hasPrefix(targetParent + "/") && Handoff.isProjectFolder(path, home: targetParent)) ? path : nil
        }
        var project = placement.project ?? Project(name: item.project.name, path: repo)
        project.branches.removeAll { $0.name == name }
        let options = placement.worktree
        let request = NewBranchRequest(projectId: project.id, name: name, isNew: false, mode: .worktree,
                                       location: sibling ? .sibling : .nested, copyIgnored: options.copyIgnored,
                                       automaticLaravelSetup: options.automaticLaravelSetup, herd: options.herd,
                                       ownDatabase: options.ownDatabase, path: safe)
        switch BranchPlanner.prepareDetailed(request, project: project, git: git) {
        case .success(let prepared): return prepared
        case .failure(let error): throw HandoffError(error.errorDescription ?? String(localized: "No pude crear el worktree de «\(name)»."))
        }
    }

    /// La carpeta queda limpia antes de traer los cambios. Si tiene lo mismo que tenía cuando mandaste la
    /// sesión, eso ya viajó y volvió: se reemplaza. Si tiene otra cosa, se guarda en un stash.
    func clearForImport(_ directory: String, item: HandoffItem, placement: Placement, notes: inout [String]) throws {
        if placement.busyDirectories.contains(where: { samePath($0, directory) }) {
            throw HandoffError(String(localized: "Hay sesiones o comandos corriendo en \(directory). Cerralos y volvé a intentar."))
        }
        let status = git.run(["status", "--porcelain"], in: directory)
        guard status.ok else { throw HandoffError(String(localized: "No pude leer \(directory): \(status.errorMessage)")) }
        guard !status.output.isEmpty else { return }
        if let sent = placement.sentTree, (try? git.handoffWorkingTree(in: directory, scratch: workDir)) == sent {
            let reset = git.run(["reset", "--hard", "--quiet"], in: directory)
            let clean = git.run(["clean", "-fdq"], in: directory)
            guard reset.ok, clean.ok else { throw HandoffError(String(localized: "No pude limpiar \(directory): \(reset.ok ? clean.errorMessage : reset.errorMessage)")) }
            return
        }
        let message = String(localized: "Havebee: lo que había en esta Mac antes de traer «\(item.session.name)»")
        let stash = git.run(["stash", "push", "--include-untracked", "--quiet", "-m", message], in: directory)
        guard stash.ok else { throw HandoffError(String(localized: "No pude guardar los cambios que había en \(directory): \(stash.errorMessage)")) }
        notes.append(String(localized: "Lo que había sin commitear en \(tilde(directory)) quedó en un stash: «\(message)»."))
    }

    func applySnapshot(from head: String, to snapshot: String, in directory: String) throws {
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let patch = workDir.appendingPathComponent("cambios-\(UUID().uuidString).patch")
        defer { try? FileManager.default.removeItem(at: patch) }
        let diff = git.run(["diff", "--binary", "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames",
                            "--src-prefix=a/", "--dst-prefix=b/", "--output=\(patch.path)", head, snapshot],
                           in: directory, timeout: 600)
        guard diff.ok else { throw HandoffError(String(localized: "No pude leer los cambios sin commitear: \(diff.errorMessage)")) }
        let size = (try? FileManager.default.attributesOfItem(atPath: patch.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else { return }
        let apply = git.run(["apply", "--whitespace=nowarn", patch.path], in: directory, timeout: 600)
        guard apply.ok else {
            throw HandoffError(String(localized: "No pude aplicar los cambios sin commitear en \(directory): \(apply.errorMessage)\nQuedaron en el commit \(snapshot.prefix(10))."))
        }
    }

    func hasCommit(_ sha: String, in repo: String) -> Bool {
        git.run(["cat-file", "-e", "\(sha)^{commit}"], in: repo).ok
    }

    func isAncestor(_ ancestor: String, of descendant: String, in repo: String) -> Bool {
        git.run(["merge-base", "--is-ancestor", ancestor, descendant], in: repo).ok
    }

    // MARK: - Conversación e historial

    /// Pone cada archivo donde lo busca su agente en esta Mac, con la carpeta de esta Mac en `"cwd"`. Lo
    /// que ya estaba se mueve a `backupsDir`.
    func install(_ item: HandoffItem, from folder: URL, directory: String) throws {
        let fm = FileManager.default
        let rewrite = HandoffFiles.directoryRewrite(from: item.directory, to: directory)
        let backup = backupsDir.appendingPathComponent(Self.stamp(Date()) + "-" + item.session.id.uuidString, isDirectory: true)
        let claudeFolder = agents.claudeConfigDir.appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(Handoff.claudeProjectFolder(directory), isDirectory: true)
        var transcript: URL?
        // Si algo falla en el medio, queda todo como estaba: media conversación nueva y media vieja no la abre nadie.
        var moved: [(from: URL, to: URL)] = []
        var written: [URL] = []
        var finished = false
        defer {
            if !finished {
                for url in written { try? fm.removeItem(at: url) }
                for move in moved.reversed() { try? fm.moveItem(at: move.to, to: move.from) }
            }
        }
        for file in item.files {
            let destination: URL
            // Ninguna ruta se sale de su carpeta (ver `Handoff.inside`).
            switch file.place {
            case .claude: destination = try Handoff.inside(claudeFolder, file.path)
            case .codex: destination = try Handoff.inside(agents.codexHome, file.path)
            case .history: destination = try Handoff.inside(historyDir, file.path)
            case .grok:
                var parts = file.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                if parts.count > 2, parts[0] == "sessions" { parts[1] = Handoff.grokFolder(parts[1], from: item.directory, to: directory) }
                destination = try Handoff.inside(agents.grokHome, parts.joined(separator: "/"))
            }
            if (try? fm.attributesOfItem(atPath: destination.path)) != nil {
                let saved = try Handoff.inside(backup.appendingPathComponent(file.place.rawValue), file.path)
                try fm.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: destination, to: saved)
                moved.append((destination, saved))
            }
            written.append(destination)
            try HandoffFiles.unpack(try Handoff.inside(folder, file.stored), to: destination,
                                    replacements: file.place == .history ? [] : rewrite)
            let id = item.session.agentSessionId ?? ""
            if (file.place == .claude && file.path == "\(id).jsonl") || file.place == .codex { transcript = destination }
        }
        finished = true
        guard let id = item.session.agentSessionId else { return }
        if item.session.kind == .claude, transcript != nil {
            // Otra copia de la misma conversación en otra carpeta (de un viaje anterior) le ganaría a esta.
            let projects = agents.claudeConfigDir.appendingPathComponent("projects", isDirectory: true)
            for name in (try? fm.contentsOfDirectory(atPath: projects.path)) ?? [] where name != claudeFolder.lastPathComponent {
                let stale = projects.appendingPathComponent(name).appendingPathComponent("\(id).jsonl")
                guard fm.fileExists(atPath: stale.path) else { continue }
                let saved = backup.appendingPathComponent("claude-\(name)").appendingPathComponent("\(id).jsonl")
                try? fm.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.moveItem(at: stale, to: saved)
            }
        }
        if let transcript {
            HistoryStore(directory: historyDir).recordTranscript(sessionId: item.session.id, agent: item.session.kind,
                                                                 conversationId: id, path: transcript.path)
        }
    }

    /// Borra los respaldos de más de dos semanas.
    /// La ruta con «~» en lugar de la carpeta personal, para los avisos.
    func tilde(_ path: String) -> String {
        path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    public func purgeBackups(now: Date = Date(), olderThan age: TimeInterval = 14 * 86_400) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: backupsDir.path)) ?? [] {
            let url = backupsDir.appendingPathComponent(name)
            guard let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) > age else { continue }
            try? fm.removeItem(at: url)
        }
    }

    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: date)
    }
}

extension GitCLI {
    /// El árbol de git de la carpeta tal como está, con los cambios sin commitear y los archivos nuevos
    /// (no los ignorados). Usa un índice aparte, copia del tuyo: no lo toca y git no relee cada archivo.
    func handoffWorkingTree(in directory: String, scratch: URL) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        let index = scratch.appendingPathComponent("index-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: index) }
        let indexPath = run(["rev-parse", "--path-format=absolute", "--git-path", "index"], in: directory)
        if indexPath.ok, fm.fileExists(atPath: indexPath.output) {
            try? fm.copyItem(atPath: indexPath.output, toPath: index.path)
        }
        let env = ["GIT_INDEX_FILE": index.path]
        if !fm.fileExists(atPath: index.path) {
            let read = run(["read-tree", "HEAD"], in: directory, timeout: timeout, environment: env)
            guard read.ok else { throw HandoffError(String(localized: "No pude leer los cambios de \(directory): \(read.errorMessage)")) }
        }
        let add = run(["add", "-A"], in: directory, timeout: 600, environment: env)
        guard add.ok else { throw HandoffError(String(localized: "No pude leer los cambios de \(directory): \(add.errorMessage)")) }
        let tree = run(["write-tree"], in: directory, timeout: timeout, environment: env)
        guard tree.ok, !tree.output.isEmpty else { throw HandoffError(String(localized: "No pude leer los cambios de \(directory): \(tree.errorMessage)")) }
        return tree.output
    }
}
