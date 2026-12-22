import AppKit
import HiveCore

/// Qué muestra la hoja de «Seguir en otro dispositivo».
public enum HandoffSheet: Identifiable, Equatable {
    /// Mandar, con estas sesiones marcadas al abrir.
    case send(Set<UUID>)
    /// Traer un paquete que llegó del otro dispositivo.
    case receive(UUID)

    public var id: String {
        switch self {
        case .send: "send"
        case .receive(let id): "receive-\(id.uuidString)"
        }
    }
}

/// Cómo va lo que se está mandando o trayendo.
public struct HandoffProgress: Equatable {
    public enum Phase: Equatable {
        case working(String)
        /// Esperando que iCloud baje el paquete.
        case downloading
        /// Ya está en la carpeta; iCloud lo está subiendo (bytes).
        case uploading(uploaded: Int64, total: Int64)
        case done
        case failed(String)
    }

    public var phase: Phase
    public var failures: [HandoffFailure] = []
    public var notes: [String] = []
    /// Las sesiones que se mandaron o se trajeron.
    public var sessions: [UUID] = []

    public init(phase: Phase, failures: [HandoffFailure] = [], notes: [String] = [], sessions: [UUID] = []) {
        self.phase = phase
        self.failures = failures
        self.notes = notes
        self.sessions = sessions
    }

    public var isBusy: Bool {
        switch phase {
        case .working, .downloading: true
        default: false
        }
    }
}

/// Dónde va a quedar una sesión que llega, para mostrarlo antes de traerla.
public enum HandoffDestination: Equatable, Sendable {
    /// En un proyecto que ya está en Havebee.
    case project(String)
    /// El repo está en disco: se suma a Havebee.
    case folder(String)
    /// No está: se clona.
    case clone(String)
    /// No se puede traer (por ejemplo, la carpeta está ocupada por otra cosa).
    case blocked(String)

    public var isBlocked: Bool { if case .blocked = self { true } else { false } }
}

/// «Seguir en otro dispositivo»: mandar sesiones por la carpeta sincronizada y traer las que llegan.
extension AppStore {
    static let noHandoffFolderMessage = String(localized: """
        No encontré iCloud Drive en esta Mac. Activalo en Ajustes del Sistema › tu nombre › iCloud › iCloud Drive, \
        en las dos Macs y con la misma cuenta, o elegí otra carpeta que sincronicen las dos.
        """)

    var handoffWorkDir: URL { environment.paths.root.appendingPathComponent("handoff/work", isDirectory: true) }

    var handoffImporter: HandoffImporter {
        var importer = HandoffImporter(agents: environment.agents, historyDir: environment.paths.historyDir,
                                       backupsDir: environment.paths.root.appendingPathComponent("handoff/backups", isDirectory: true),
                                       workDir: handoffWorkDir, home: environment.home.path)
        importer.allowsLocalRemotes = environment.allowsLocalRemotes
        return importer
    }

    /// Las copias de lo que pisa una sesión que llega por la cuenta: aparte, para borrarlas al salir de ella.
    var accountInstallBackupsDir: URL { environment.paths.root.appendingPathComponent("handoff/account-backups", isDirectory: true) }

    /// Se ofrece «Seguir en otro dispositivo» por la carpeta sincronizada: solo donde está disponible y sin la
    /// cuenta, que sigue cada sesión con «Seguir acá» (D-S1).
    public var offersHandoff: Bool { environment.handoff.isAvailable && !accountSyncActive }

    /// Dónde van los paquetes, como lo ves en Finder.
    public var handoffFolderLabel: String {
        if let custom = environment.handoff.customFolder() { return custom.lastPathComponent }
        return environment.handoff.root() == nil ? String(localized: "Sin carpeta") : "iCloud Drive"
    }

    // MARK: - Mandar

    /// Las sesiones que se pueden mandar, en el orden del árbol.
    public var handoffCandidates: [(project: Project, branch: Branch, session: Session)] {
        projects.flatMap { project in
            project.branches.flatMap { branch in
                branch.activeSessions.filter { $0.sentAway == nil }.map { (project, branch, $0) }
            }
        }
    }

    /// Las que conviene mandar: las abiertas y las que usaste en las últimas 12 horas.
    func suggestedHandoff() -> Set<UUID> {
        let since = environment.now().addingTimeInterval(-12 * 3600)
        return Set(handoffCandidates.filter { runtimes[$0.session.id]?.isRunning == true || $0.session.lastUsedAt >= since }
            .map(\.session.id))
    }

    public func openSendToOtherMac(_ sessions: Set<UUID>? = nil) {
        if handoffProgress?.isBusy != true { handoffProgress = nil }
        handoffSheet = .send(sessions ?? suggestedHandoff())
    }

    /// Corta esas sesiones (sin olvidar si estaban trabajando: en el otro dispositivo se retoman), las guarda en
    /// un paquete en la carpeta sincronizada y las marca «En tu otro dispositivo». Después espera que iCloud lo suba.
    public func sendToOtherMac(_ ids: [UUID]) async {
        guard handoffProgress?.isBusy != true else { return }
        guard let root = environment.handoff.root() else {
            handoffProgress = HandoffProgress(phase: .failed(Self.noHandoffFolderMessage))
            return
        }
        environment.handoff.enable()
        let ids = ids.filter { id in sessionContext(id).map { !$0.session.isArchived && $0.session.sentAway == nil } ?? false }
        guard !ids.isEmpty else { return }
        handoffProgress = HandoffProgress(phase: .working(String(localized: "Cerrando las sesiones…")))
        sendingAway.formUnion(ids)
        defer { sendingAway.subtract(ids) }
        await stopForHandoff(ids)
        let sources = ids.compactMap { sessionContext($0) }
            .map { HandoffExporter.Source(project: $0.project, branch: $0.branch, session: $0.session) }
        let exporter = HandoffExporter(agents: environment.agents, historyDir: environment.paths.historyDir, workDir: handoffWorkDir)
        let machine = environment.handoff.machine
        let now = environment.now()
        let report = handoffReporter()
        let outcome = await Task.detached(priority: .userInitiated) { () -> Result<HandoffExporter.Result, Error> in
            Result { try exporter.export(sources, machine: machine, to: root, now: now, progress: report) }
        }.value
        let result: HandoffExporter.Result
        switch outcome {
        case .failure(let error):
            handoffProgress = HandoffProgress(phase: .failed(String(localized: "No pude guardar las sesiones: \(error.localizedDescription)")))
            return
        case .success(let value):
            result = value
        }
        guard let package = result.package else {
            handoffProgress = HandoffProgress(phase: .failed(String(localized: "No pude guardar ninguna sesión.")), failures: result.failures)
            return
        }
        for item in package.manifest.items {
            projects.updateSession(item.id) {
                $0.sentAway = SentAway(package: package.id, at: now, tree: item.code?.tree)
                $0.keepPromptAsDraft()
            }
        }
        saveNow()
        handoffProgress = HandoffProgress(phase: .uploading(uploaded: 0, total: 0), failures: result.failures,
                                          sessions: package.manifest.items.map(\.id))
        await watchUpload(package)
    }

    /// Corta los procesos y espera que terminen: un agente guarda su conversación al recibir SIGTERM. Como
    /// al cerrar Havebee, no se borra lo que estaban haciendo: el otro dispositivo lo retoma.
    func stopForHandoff(_ ids: [UUID]) async {
        var agents: [HiveTerminalView] = []
        for id in ids {
            guard let rt = runtimes[id] else { continue }
            rt.isLaunching = false
            guard let terminal = rt.terminal, terminal.isProcessRunning else { continue }
            rt.isStopping = true
            if rt.kind.isAgent { agents.append(terminal) } else { terminal.hangUp() }
        }
        for terminal in agents { await waitForExit(terminal, timeout: 5) }
        for id in ids {
            guard let rt = runtimes[id] else { continue }
            tearDown(rt.terminal)
            rt.terminal = nil
            rt.events = nil
            rt.status = .dormant
            rt.isStopping = false
            rt.unseen = false
            rt.backgroundAgents = 0
            rt.backgroundCommands = 0
        }
        updateBadge()
    }

    /// Hasta que iCloud termine de subir el paquete (en otra carpeta, termina enseguida).
    func watchUpload(_ package: HandoffPackage) async {
        while true {
            let progress = await Task.detached(priority: .utility) { package.uploadProgress() }.value
            guard case .uploading? = handoffProgress?.phase, handoffSheet != nil else { return }
            if progress.uploaded >= progress.total {
                handoffProgress?.phase = .done
                return
            }
            handoffProgress?.phase = .uploading(uploaded: progress.uploaded, total: progress.total)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    func handoffReporter() -> @Sendable (String) -> Void {
        { [weak self] message in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.handoffProgress?.isBusy == true else { return }
                    self.handoffProgress?.phase = .working(message)
                }
            }
        }
    }

    /// La sesión que habías mandado sigue acá: deja de estar en el paquete (si el otro dispositivo todavía no la
    /// trajo) y se abre.
    public func resumeHere(_ id: UUID) {
        guard let sent = sessionContext(id)?.session.sentAway else { return }
        projects.updateSession(id) { $0.sentAway = nil }
        saveNow()
        if let root = environment.handoff.root() {
            Task.detached(priority: .utility) {
                guard let package = Handoff.packages(in: root).first(where: { $0.id == sent.package }) else { return }
                try? Handoff.remove(sessions: [id], from: package)
            }
        }
        activate(id)
    }

    /// Elegí otra carpeta sincronizada (Dropbox, Google Drive…) en lugar de iCloud Drive. Las dos Macs
    /// tienen que usar la misma.
    public func chooseHandoffFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Usar esta carpeta")
        panel.message = String(localized: "Elegí una carpeta que sincronicen tus dos Macs. Havebee guarda las sesiones en «Havebee/Sesiones en camino».")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        environment.handoff.setCustomFolder(url)
        Task { await scanIncomingHandoffs() }
    }

    public func useICloudForHandoff() {
        environment.handoff.setCustomFolder(nil)
        Task { await scanIncomingHandoffs() }
    }

    // MARK: - Traer

    /// Cada tanto (al volver a la app) se fija si llegaron sesiones. Solo después de usar la función una vez.
    public func checkIncomingHandoffs() {
        guard offersHandoff, environment.handoff.isEnabled(), Date().timeIntervalSince(lastHandoffScan) > 20 else { return }
        Task { await scanIncomingHandoffs() }
    }

    func scanIncomingHandoffs() async {
        lastHandoffScan = Date()
        guard let root = environment.handoff.root() else {
            incomingHandoffs = []
            return
        }
        let me = environment.handoff.machine.id
        let found = await Task.detached(priority: .utility) {
            Handoff.packages(in: root).filter { $0.manifest.machine.id != me && $0.manifest.format <= Handoff.format }
        }.value
        let visible = found.filter { !dismissedHandoffs.contains($0.id) }
        if visible != incomingHandoffs { incomingHandoffs = visible }
    }

    /// Archivo › Traer del otro dispositivo…
    public func openReceiveFromOtherMac() async {
        guard environment.handoff.root() != nil else {
            alert = AppAlert(title: String(localized: "No encontré iCloud Drive"), message: Self.noHandoffFolderMessage)
            return
        }
        environment.handoff.enable()
        dismissedHandoffs.removeAll()
        await scanIncomingHandoffs()
        guard let first = incomingHandoffs.first else {
            alert = AppAlert(title: String(localized: "No hay sesiones en camino"),
                             message: String(localized: "Cuando en tu otro dispositivo elijas «Seguir en otro dispositivo», van a aparecer acá. Si ya las mandaste, esperá un momento a que iCloud las traiga."))
            return
        }
        openReceive(first.id)
    }

    public func openReceive(_ packageId: UUID) {
        if handoffProgress?.isBusy != true { handoffProgress = nil }
        handoffSheet = .receive(packageId)
    }

    /// Dónde va a quedar cada sesión del paquete (sin tocar nada).
    public func handoffDestinations(_ package: HandoffPackage) async -> [UUID: HandoffDestination] {
        let importer = handoffImporter
        let snapshot = projects
        let machine = package.manifest.machine
        return await Task.detached(priority: .userInitiated) {
            let known = importer.knownProjects(snapshot)
            var result: [UUID: HandoffDestination] = [:]
            for item in package.manifest.items {
                do {
                    switch try importer.locate(item, from: machine, known: known) {
                    case .scratch(let path), .known(_, let path): result[item.id] = .project(path)
                    case .folder(let path): result[item.id] = .folder(path)
                    case .clone(_, let path): result[item.id] = .clone(path)
                    }
                } catch {
                    result[item.id] = .blocked(error.localizedDescription)
                }
            }
            return result
        }.value
    }

    /// «Ahora no»: el aviso no vuelve a aparecer hasta que reabras Havebee (Archivo › Traer lo muestra igual).
    public func dismissIncoming(_ packageId: UUID) {
        dismissedHandoffs.insert(packageId)
        incomingHandoffs.removeAll { $0.id == packageId }
    }

    /// Trae las sesiones elegidas de un paquete: espera que iCloud lo baje, ubica cada proyecto (o lo
    /// clona), deja la rama y la carpeta como estaban y la conversación lista para retomar.
    public func receiveFromOtherMac(_ packageId: UUID, sessions selected: Set<UUID>) async {
        guard handoffProgress?.isBusy != true, let package = incomingHandoffs.first(where: { $0.id == packageId }) else { return }
        handoffProgress = HandoffProgress(phase: .downloading)
        let deadline = Date().addingTimeInterval(15 * 60)
        while !(await Task.detached(priority: .userInitiated) { package.missingFiles() }.value).isEmpty {
            guard Date() < deadline, handoffSheet != nil else {
                handoffProgress = HandoffProgress(phase: .failed(
                    String(localized: "iCloud todavía no terminó de bajar las sesiones. Dejá esta Mac conectada a internet y volvé a intentar.")))
                return
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        handoffProgress = HandoffProgress(phase: .working(String(localized: "Buscando tus proyectos…")))
        let importer = handoffImporter
        let snapshot = projects
        var known = await Task.detached(priority: .userInitiated) { importer.knownProjects(snapshot) }.value
        let worktree = await handoffWorktreeOptions()
        let machine = package.manifest.machine
        let report = handoffReporter()
        var progress = HandoffProgress(phase: .done)
        var done: [UUID] = []
        for var item in package.manifest.items where selected.contains(item.id) {
            handoffProgress?.phase = .working(String(localized: "Trayendo «\(item.session.name)»…"))
            // La carpeta no está cifrada: lo que diga el paquete no pone a trabajar a nadie sin que lo pidas.
            item.session.pendingWork?.onlyIfAsked = true
            let result = await installHandoffItem(item, from: package.url, machine: machine, known: known, worktree: worktree,
                                                  sentTree: sessionContext(item.id)?.session.sentAway?.tree, report: report)
            switch result {
            case .success(let (imported, projectId)):
                if let projectId, !known.contains(where: { $0.id == projectId }) {
                    known.append(.init(id: projectId, path: imported.projectPath, isScratch: false,
                                       remotes: Set(item.project.remotes.map(Handoff.normalizedRemote))))
                }
                progress.notes += imported.notes
                done.append(item.id)
            case .failure(let error):
                progress.failures.append(HandoffFailure(sessionId: item.id, name: item.session.name, message: error.localizedDescription))
            }
        }
        saveNow()
        let finished = Set(done)
        await Task.detached(priority: .utility) {
            try? Handoff.remove(sessions: finished, from: package)
            importer.purgeBackups()
        }.value
        await scanIncomingHandoffs()
        progress.sessions = done
        if done.isEmpty { progress.phase = .failed(String(localized: "No pude traer ninguna sesión.")) }
        handoffProgress = progress
        refreshGit()
        // Las que quedaron a medias te esperan en el Inicio, con «Retomar».
        if done.contains(where: { sessionContext($0)?.session.pendingWork != nil }) {
            select(nil)
        } else if let first = done.first {
            select(.session(first))
        }
    }

    /// Cómo crear un worktree que falta al traer una sesión: con los ajustes de «Nueva rama».
    func handoffWorktreeOptions() async -> HandoffImporter.WorktreeOptions {
        let herdRoot = HerdSites.defaultRoot(home: environment.home)
        let herd = await Task.detached(priority: .userInitiated) { HerdSites.parse(configRoot: herdRoot) }.value
        let ownDatabase = UserDefaults.standard.object(forKey: "worktreeOwnDatabase") as? Bool ?? true
        return .init(copyIgnored: true, automaticLaravelSetup: true, herd: herd, ownDatabase: ownDatabase)
    }

    /// Trae una sesión de un paquete (de la carpeta sincronizada o de la cuenta): ubica el proyecto (o lo
    /// clona), deja la rama y la carpeta como estaban, pone la conversación y la suma al árbol.
    func installHandoffItem(_ item: HandoffItem, from url: URL, machine: HandoffMachine, known: [HandoffImporter.KnownProject],
                            worktree: HandoffImporter.WorktreeOptions, sentTree: String?, backups: URL? = nil,
                            report: @escaping @Sendable (String) -> Void) async -> Result<(HandoffImporter.Imported, UUID?), Error> {
        if let rt = runtimes[item.id], rt.isRunning || rt.isLaunching {
            return .failure(HandoffError(String(localized: "Está abierta en esta computadora. Detenela y volvé a intentar.")))
        }
        do { try Handoff.validateAgent(item, replacing: sessionContext(item.id)?.session) } catch { return .failure(error) }
        let importer = { () -> HandoffImporter in
            var importer = handoffImporter
            if let backups { importer.backupsDir = backups }
            return importer
        }()
        let located = await Task.detached(priority: .userInitiated) {
            Result { try importer.locate(item, from: machine, known: known) }
        }.value
        let repository: HandoffImporter.Repository
        switch located {
        case .failure(let error): return .failure(error)
        case .success(let value): repository = value
        }
        var project: Project?
        if case .known(let id, _) = repository { project = self.project(id) }
        let placement = HandoffImporter.Placement(repository: repository, project: project, busyDirectories: busyDirectories(),
                                                  sentTree: sentTree, worktree: worktree)
        let git = environment.git
        gitOperations += 1
        gitGeneration += 1
        let result = await Task.detached(priority: .userInitiated) { () -> Result<(HandoffImporter.Imported, GitHead), Error> in
            Result {
                let imported = try importer.importItem(item, from: url, placement: placement, progress: report)
                return (imported, git.head(imported.projectPath))
            }
        }.value
        gitOperations -= 1
        gitGeneration += 1
        switch result {
        case .failure(let error): return .failure(error)
        case .success(let (imported, head)):
            return .success((imported, adoptImported(item, imported, repository: repository, mainHead: head)))
        }
    }

    /// Las carpetas con algo corriendo en Havebee (sesiones o comandos): traer una sesión no las toca.
    func busyDirectories() -> [String] {
        projects.flatMap { project in project.branches.filter { hasRunningWork($0) }.map { project.directory(for: $0) } }
    }

    /// Suma al árbol la sesión que llegó: en su proyecto (o uno nuevo, si se clonó) y en su rama. Si la
    /// sesión ya estaba acá (la habías mandado vos), la reemplaza por la que vuelve. Devuelve el proyecto.
    @discardableResult
    func adoptImported(_ item: HandoffItem, _ imported: HandoffImporter.Imported, repository: HandoffImporter.Repository,
                       mainHead: GitHead) -> UUID? {
        // Si ya estaba (la habías mandado, o vive en otra computadora de la cuenta), queda en su lugar.
        let old = sessionContext(item.id)
        if old != nil {
            tearDown(runtimes[item.id]?.terminal)
            runtimes[item.id] = nil
        }
        let projectId: UUID
        switch repository {
        case .scratch(let home):
            projects.ensureScratch(home: home)
            guard let scratch = projects.scratch else { return nil }
            projectId = scratch.id
        case .known(let id, _):
            projectId = id
        case .folder, .clone:
            if let existing = projects.first(where: { samePath($0.path, imported.projectPath) }) {
                projectId = existing.id
            } else {
                var project = Project(name: item.project.name, path: imported.projectPath, commands: item.project.commands)
                AppearanceDefaults.apply(to: &project, others: projects, logos: environment.logos)
                if let color = item.project.color { project.color = color }
                if let icon = item.project.icon { project.icon = icon }
                projects.insertRepo(project)
                projectId = project.id
            }
        }
        guard let project = project(projectId) else { return nil }
        // Si git no pudo decir la rama, la lee la próxima revisión.
        if !project.isScratch, mainHead.problem == nil {
            mainHeads[projectId] = mainHead.branch ?? ""
            confirmedHeads.insert(projectId)
        }
        let branchId: UUID
        if project.isScratch {
            guard let first = project.branches.first else { return nil }
            branchId = first.id
        } else if let existing = project.branches.first(where: { $0.name == imported.branch.name }) {
            projects.updateBranch(existing.id) { branch in
                branch.mode = imported.branch.mode
                branch.worktreePath = imported.branch.worktreePath
                branch.absent = nil
                if imported.branch.setupCommand != nil {
                    branch.setupCommand = imported.branch.setupCommand
                    branch.herdSite = imported.branch.herdSite
                    branch.ownDatabase = imported.branch.ownDatabase
                }
            }
            if let path = imported.branch.worktreePath {
                projects.updateProject(projectId) { $0.ignoredWorktrees.removeAll { samePath($0, path) } }
                missingWorktrees.remove(path)
            }
            branchId = existing.id
        } else {
            var branch = imported.branch
            if projects.branchContext(item.branch.id) == nil { branch.id = item.branch.id }
            branch.color = item.branch.color
            projects.updateProject(projectId) { p in
                if let path = branch.worktreePath { p.ignoredWorktrees.removeAll { samePath($0, path) } }
                p.branches.append(branch)
            }
            branchId = branch.id
        }
        var session = item.session
        session.sentAway = nil
        session.elsewhere = nil
        // Lo que escribiste acá y no salió sigue a la vista: la que llega no lo borra.
        var mine = old?.session
        mine?.keepPromptAsDraft()
        if let draft = mine?.recoveredDraft { session.keepDraft(draft) }
        // Vuelve sin nombre propio (el de acá salía del borrador y no viajó): sigue con el que tenía.
        if let mine, SessionTitle.canRename(session) {
            session.name = mine.name
            session.autoNamed = mine.autoNamed
        }
        // Si allá cambió de IA, el modelo de acá ya no sirve.
        let start = mine?.kind == item.session.kind ? mine?.start : mine?.start?.moving(to: item.session.kind)
        session.start = .arriving(start, with: item.session.start, kind: item.session.kind)
        // El número de su pestaña es el de acá: el que trae vale entre las pestañas de la otra computadora.
        let tabOrder = projects.takeTabOrder(in: projectId)
        session.tabOrder = self.project(projectId)?.allSessions.first { $0.id == session.id }?.tabOrder ?? tabOrder
        if let old, old.branch.id == branchId {
            projects.updateBranch(branchId) { branch in
                if let index = branch.sessions.firstIndex(where: { $0.id == session.id }) { branch.sessions[index] = session }
            }
        } else {
            if let old { projects.updateBranch(old.branch.id) { $0.sessions.removeAll { $0.id == item.id } } }
            projects.updateBranch(branchId) { $0.sessions.append(session) }
        }
        runtimes[session.id] = SessionRuntime(sessionId: session.id, kind: session.kind)
        expanded.formUnion([projectId, branchId])
        historyVersions[session.id, default: 0] += 1
        if imported.branch.setupCommand != nil { retryPreparation(branchId) }
        scheduleSave()
        return projectId
    }
}
