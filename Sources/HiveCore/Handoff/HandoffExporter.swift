import Foundation

/// Arma el paquete para tu otro dispositivo. Bloquea (git y archivos grandes): correrlo fuera del hilo principal.
public struct HandoffExporter: Sendable {
    public var agents: AgentStorage
    public var historyDir: URL
    public var git: GitCLI
    /// Carpeta local (en el mismo disco que la sincronizada) donde se arma antes de moverlo: el otro dispositivo
    /// nunca ve un paquete a medias.
    public var workDir: URL
    /// Solo por la cuenta, que va cifrada. En la carpeta sincronizada cualquiera que la abra leería lo que
    /// escribiste y no llegaste a mandar.
    public var carriesDrafts: Bool

    public init(agents: AgentStorage, historyDir: URL, git: GitCLI = GitCLI(), workDir: URL, carriesDrafts: Bool = false) {
        self.agents = agents
        self.historyDir = historyDir
        self.git = git
        self.workDir = workDir
        self.carriesDrafts = carriesDrafts
    }

    public struct Source: Sendable {
        public var project: Project
        public var branch: Branch
        public var session: Session

        public init(project: Project, branch: Branch, session: Session) {
            self.project = project
            self.branch = branch
            self.session = session
        }
    }

    public struct Result: Sendable {
        /// Nil si no salió ninguna.
        public var package: HandoffPackage?
        public var failures: [HandoffFailure]
    }

    /// Guarda cada sesión en un paquete nuevo dentro de `root`. Si una falla, sigue con las otras y la
    /// devuelve en `failures`. Al terminar borra los paquetes anteriores de esta Mac que ya no sirven
    /// (los de las mismas sesiones que todavía nadie trajo).
    public func export(_ sources: [Source], machine: HandoffMachine, to root: URL, id: UUID = UUID(), now: Date = Date(),
                       progress: @Sendable (String) -> Void = { _ in }) throws -> Result {
        let fm = FileManager.default
        let staging = workDir.appendingPathComponent("\(id.uuidString)", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        var items: [HandoffItem] = []
        var failures: [HandoffFailure] = []
        for source in sources {
            progress(String(localized: "Guardando «\(source.session.name)»…"))
            let folder = staging.appendingPathComponent(source.session.id.uuidString, isDirectory: true)
            do {
                items.append(try item(source, into: folder))
            } catch {
                try? fm.removeItem(at: folder)
                failures.append(HandoffFailure(sessionId: source.session.id, name: source.session.name,
                                               message: error.localizedDescription))
            }
        }
        guard !items.isEmpty else { return Result(package: nil, failures: failures) }
        let manifest = HandoffManifest(id: id, createdAt: now, machine: machine, items: items)
        try Handoff.encoder.encode(manifest).write(to: staging.appendingPathComponent(Handoff.manifestName), options: .atomic)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try fm.moveItem(at: staging, to: destination)
        // Un paquete anterior de esta Mac con las mismas sesiones quedó viejo.
        let sent = Set(items.map(\.id))
        for old in Handoff.packages(in: root) where old.id != id && old.manifest.machine.id == machine.id
            && Set(old.manifest.items.map(\.id)).isSubset(of: sent) {
            try? fm.removeItem(at: old.url)
        }
        return Result(package: HandoffPackage(url: destination, manifest: manifest), failures: failures)
    }

    func item(_ source: Source, into folder: URL) throws -> HandoffItem {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let directory = source.project.directory(for: source.branch)
        var code: HandoffCode?
        var remotes: [String] = []
        if !source.project.isScratch {
            guard fm.fileExists(atPath: directory) else { throw HandoffError(String(localized: "No existe la carpeta \(directory).")) }
            remotes = remoteURLs(in: directory)
            code = try captureCode(in: directory, key: source.session.id.uuidString, into: folder)
        }
        var session = source.session
        session.sentAway = nil
        if !carriesDrafts {
            // Tampoco el nombre, si salió de ahí: es el comienzo del texto. Va como automático: al volver, la
            // sesión recupera el que tiene acá.
            if session.isNamedAfterDraft {
                session.name = source.branch.nextSessionName(for: session.kind)
                session.autoNamed = nil
            }
            session.recoveredDraft = nil
        }
        var files = try conversationFiles(session, into: folder)
        files += try historyFiles(session, place: source.project.isScratch ? source.project.name
            : "\(source.project.name) › \(source.branch.name)", into: folder)
        // Un pedido sin mandar no sale de esta computadora. Que va en solo lectura, sí.
        session.start = .restricting(nil, with: session.start)
        let icon: ProjectIcon? = if case .image = source.project.icon { nil } else { source.project.icon }
        return HandoffItem(
            project: HandoffProject(id: source.project.id, name: source.project.name, path: source.project.path, remotes: remotes,
                                    isScratch: source.project.isScratch, color: source.project.color, icon: icon,
                                    commands: source.project.commands),
            branch: HandoffBranch(id: source.branch.id, name: source.branch.name, mode: source.branch.mode,
                                  worktreePath: source.branch.worktreePath, color: source.branch.color),
            session: session, directory: directory, code: code, files: files)
    }

    /// Las URLs de los remotos, `origin` primero.
    func remoteURLs(in directory: String) -> [String] { git.remoteURLs(in: directory) }

    /// Lo que hace falta para dejar la carpeta igual en el otro dispositivo: el commit, los cambios sin commitear
    /// (en un commit aparte armado con un índice propio, sin tocar el tuyo) y lo que no está en ningún remoto.
    func captureCode(in directory: String, key: String, into folder: URL) throws -> HandoffCode? {
        guard let head = git.revision("HEAD", in: directory) else { return nil }
        let branchResult = git.run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: directory)
        let branch = branchResult.ok && !branchResult.output.isEmpty ? branchResult.output : nil
        let upstreamResult = git.run(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"], in: directory)
        let upstream = upstreamResult.ok && !upstreamResult.output.isEmpty ? upstreamResult.output : nil

        let fm = FileManager.default
        let tree = try git.handoffWorkingTree(in: directory, scratch: workDir)
        var snapshot: String?
        var changed = 0
        if tree != git.run(["rev-parse", "--verify", "HEAD^{tree}"], in: directory).output {
            let identity = ["GIT_AUTHOR_NAME": "Havebee", "GIT_AUTHOR_EMAIL": "havebee@localhost",
                            "GIT_COMMITTER_NAME": "Havebee", "GIT_COMMITTER_EMAIL": "havebee@localhost"]
            let commit = git.run(["commit-tree", tree, "-p", head, "-m", "Havebee: cambios sin commitear"],
                                 in: directory, timeout: git.timeout, environment: identity)
            guard commit.ok, !commit.output.isEmpty else { throw HandoffError(String(localized: "No pude guardar los cambios: \(commit.errorMessage)")) }
            snapshot = commit.output
            let names = git.run(["diff", "--name-only", "--no-renames", head, commit.output], in: directory)
            changed = names.output.split(separator: "\n").count
        }

        let unpushed = Int(git.run(["rev-list", "--count", head, "--not", "--remotes"], in: directory).output) ?? 0
        var bundle: String?
        var bundleSize: Int64?
        if snapshot != nil || unpushed > 0 {
            let ref = "refs/havebee/handoff/\(key)"
            let update = git.run(["update-ref", ref, snapshot ?? head], in: directory)
            guard update.ok else { throw HandoffError(String(localized: "No pude preparar el código: \(update.errorMessage)")) }
            defer { git.run(["update-ref", "-d", ref], in: directory) }
            let file = folder.appendingPathComponent("code.bundle")
            let created = git.run(["bundle", "create", file.path, ref, "--not", "--remotes"], in: directory, timeout: 900)
            if created.ok {
                bundle = "code.bundle"
                bundleSize = (try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value
            } else if !created.errorMessage.contains("empty bundle") {
                throw HandoffError(String(localized: "No pude guardar el código: \(created.errorMessage)"))
            }
        }
        return HandoffCode(branch: branch, head: head, snapshot: snapshot, tree: tree, upstream: upstream, bundle: bundle,
                           bundleSize: bundleSize, changedFiles: changed, unpushedCommits: unpushed)
    }

    /// La conversación del agente: el transcript de Claude (con sus subagentes), el rollout de Codex o
    /// la sesión de Grok. Gemini no deja retomarla en otra carpeta: viaja solo el historial de Havebee.
    func conversationFiles(_ session: Session, into folder: URL) throws -> [HandoffFile] {
        try Self.conversationLocations(session, agents: agents).map { try pack($0.url, place: $0.place, path: $0.path, into: folder) }
    }

    /// Dónde está la conversación del agente de una sesión: el transcript de Claude (con sus subagentes),
    /// el rollout de Codex o la sesión de Grok. `path` es relativo a su lugar (`place`). Busca en disco.
    public static func conversationLocations(_ session: Session, agents: AgentStorage) -> [ConversationLocation] {
        guard let id = session.agentSessionId, !id.isEmpty else { return [] }
        var found: [ConversationLocation] = []
        switch session.kind {
        case .claude:
            guard let transcript = agents.claudeTranscriptURL(id) else { return [] }
            found.append(ConversationLocation(url: transcript, place: .claude, path: "\(id).jsonl"))
            let extras = transcript.deletingLastPathComponent().appendingPathComponent(id, isDirectory: true)
            found += files(under: extras).map { ConversationLocation(url: $0.url, place: .claude, path: "\(id)/\($0.relative)") }
        case .codex:
            guard let rollout = agents.codexRolloutURL(id) else { return [] }
            found.append(ConversationLocation(url: rollout, place: .codex,
                                              path: relative(rollout, to: agents.codexHome) ?? "sessions/\(rollout.lastPathComponent)"))
        case .grok:
            guard let session = agents.grokSessionURL(id), let base = relative(session, to: agents.grokHome) else { return [] }
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: session.path, isDirectory: &isDirectory)
            if isDirectory.boolValue {
                found += files(under: session).map { ConversationLocation(url: $0.url, place: .grok, path: "\(base)/\($0.relative)") }
            } else {
                found.append(ConversationLocation(url: session, place: .grok, path: base))
            }
        case .gemini, .shell:
            return []
        }
        return found
    }

    func historyFiles(_ session: Session, place: String, into folder: URL) throws -> [HandoffFile] {
        let store = HistoryStore(directory: historyDir)
        let markdown = store.markdownURL(session.id)
        return try [store.jsonlURL(session.id), markdown, store.fullURL(session.id), store.segmentsURL(session.id)]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .map { url in
                guard url == markdown, !carriesDrafts else { return try pack(url, place: .history, path: url.lastPathComponent, into: folder) }
                // El título quedó escrito con el nombre de ese momento, que pudo salir de un borrador: va con el que viaja.
                let copy = folder.appendingPathComponent(url.lastPathComponent)
                defer { try? FileManager.default.removeItem(at: copy) }
                try (Data(HistoryStore.heading(session, place: place).utf8) + Data(contentsOf: url).drop { $0 != 0x0A }).write(to: copy)
                return try pack(copy, place: .history, path: url.lastPathComponent, into: folder)
            }
    }

    private func pack(_ url: URL, place: HandoffFile.Place, path: String, into folder: URL) throws -> HandoffFile {
        try Self.packFile(url, place: place, path: path, into: folder)
    }

    /// Guarda un archivo comprimido en la carpeta de una sesión del paquete, como lo lee el importador.
    public static func packFile(_ url: URL, place: HandoffFile.Place, path: String, into folder: URL) throws -> HandoffFile {
        let stored = "\(place.rawValue)/\(path).lzfse"
        let size = try HandoffFiles.pack(url, to: folder.appendingPathComponent(stored))
        return HandoffFile(place: place, path: path, stored: stored, size: size)
    }

    private static func files(under dir: URL) -> [(url: URL, relative: String)] {
        guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var found: [(URL, String)] = []
        for case let file as URL in walker {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let path = relative(file, to: dir) else { continue }
            found.append((file, path))
        }
        return found.sorted { $0.1 < $1.1 }
    }

    private static func relative(_ url: URL, to base: URL) -> String? {
        let path = url.resolvingSymlinksInPath().path
        let root = base.resolvingSymlinksInPath().path
        guard path.hasPrefix(root + "/") else { return nil }
        return String(path.dropFirst(root.count + 1))
    }
}

/// Un archivo de la conversación de un agente, y dónde va en otra computadora.
public struct ConversationLocation: Sendable, Hashable {
    public let url: URL
    public let place: HandoffFile.Place
    /// Relativo a su lugar: `<id>.jsonl` para Claude, `sessions/2026/11/23/rollout-….jsonl` para Codex.
    public let path: String
}
