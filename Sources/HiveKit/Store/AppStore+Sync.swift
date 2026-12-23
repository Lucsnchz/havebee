import AppKit
import HiveCore

/// Un proyecto de la cuenta que no está en esta computadora: «Clonar», «Ya lo tengo…» u «Ocultar en esta
/// computadora» (`docs/specs/sincronizacion.md`, 3.1).
public struct AwayProject: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let color: TintColor?
    /// El remoto para clonarlo (nil: no tiene, solo se puede elegir la carpeta).
    public let remote: String?
    /// Dónde va al clonarlo: la misma carpeta relativa a tu carpeta personal.
    public let folder: String
    public let sessions: Int
}

/// La sincronización de la cuenta en esta computadora. Vive mientras la cuenta está lista.
@MainActor
final class AccountSync {
    let objects: ObjectSync
    let files: FileSync
    let device: String
    let file: URL
    var state: ProjectSyncState
    var clock: SyncClock
    /// Los remotos de cada carpeta (se leen de git una vez).
    var remotes: [String: [String]] = [:]
    var task: Task<Void, Never>?
    var again = false
    var loop: Task<Void, Never>?
    var upload: DispatchWorkItem?
    var defaultsObserver: NSObjectProtocol?
    /// Lo último que falló (sin conexión, por ejemplo), para Ajustes › Cuenta.
    var problem: String?
    /// Dónde está la conversación de cada sesión («<sesión>|<conversación>»): buscarla en disco cuesta.
    var conversations: [String: [ConversationLocation]] = [:]
    /// Cuándo se subió por última vez la conversación de cada sesión (mientras el agente trabaja, cada
    /// tanto: cada subida chica es una parte más, y a las 64 se vuelve a subir entera).
    var conversationUploads: [UUID: Date] = [:]
    /// La última vez que se miró si hay computadoras nuevas esperando, y las que ya se avisaron.
    var lastAccountRefresh: Date?
    var notifiedInvites: Set<UUID> = []
    /// Las sesiones que vivían acá al empezar la pasada: si un lease dice que ahora las tiene otra, se sueltan.
    var localSessions: Set<UUID> = []
    /// «Seguir acá», «Seguir igual» o «Cancelar» que todavía no se escribieron en la cuenta.
    var wanted: [UUID: FollowAction] = [:]
    /// Sesiones que llegaron y no se pudieron instalar: se vuelve a intentar con «Reintentar».
    var failedInstalls: Set<UUID> = []

    init(objects: ObjectSync, files: FileSync, device: String, file: URL, state: ProjectSyncState) {
        self.objects = objects
        self.files = files
        self.device = device
        self.file = file
        self.state = state
        clock = state.clock(device: device)
    }

    func save() {
        state.remember(clock)
        try? state.save(file)
    }
}

/// Para sacar lo que se bajó del closure de `ObjectSync.fetch`.
final class FetchedData: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data?
    var value: Data? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

extension AppStore {
    // MARK: - Arrancar y parar

    func accountPhaseChanged(_ phase: AccountModel.Phase) {
        switch phase {
        case .ready: startAccountSync()
        case .signedOut:
            if let sync = accountSync { forgetOtherComputers(sync) }
            stopAccountSync()
        default: break
        }
    }

    func startAccountSync() {
        guard accountSync == nil, !isShuttingDown, let context = account.syncContext else { return }
        let folder = environment.paths.syncDir
        let objects = ObjectSync(api: context.api, key: context.key, accountId: context.accountId,
                                 file: folder.appendingPathComponent("objects.json"))
        let file = folder.appendingPathComponent("projects.json")
        let files = FileSync(objects: objects, accountId: context.accountId, file: folder.appendingPathComponent("files.json"),
                             backups: environment.paths.backupsDir.appendingPathComponent("history", isDirectory: true))
        let sync = AccountSync(objects: objects, files: files, device: context.device, file: file,
                               state: ProjectSyncState.load(file, accountId: context.accountId))
        accountSync = sync
        accountSyncActive = true
        account.syncStatus = .starting
        refreshAwayProjects()
        guard let interval = environment.account.syncInterval else { return }
        // Un ajuste que cambiaste sube enseguida, sin esperar la próxima vuelta.
        sync.defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                                       object: environment.defaults, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.accountSyncChanged() }
        }
        sync.loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncNow()
                // Mientras esperás una sesión de otra computadora, se mira más seguido.
                let waiting = self?.following.values.contains { phase in
                    if case .failed = phase { false } else { true }
                } == true
                try? await Task.sleep(for: waiting ? .seconds(3) : interval)
            }
        }
    }

    func stopAccountSync() {
        accountSync?.loop?.cancel()
        accountSync?.upload?.cancel()
        if let observer = accountSync?.defaultsObserver { NotificationCenter.default.removeObserver(observer) }
        accountSync = nil
        accountSyncActive = false
        awayProjects = []
        following = [:]
    }

    /// Cambió algo acá: se sube en un rato, juntando los cambios seguidos.
    func accountSyncChanged() {
        guard let sync = accountSync, environment.account.syncInterval != nil else { return }
        sync.upload?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.syncSoon() }
        }
        sync.upload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + environment.account.uploadDelay, execute: work)
    }

    /// Al traer Havebee al frente, o después de un cambio.
    func syncSoon() {
        guard accountSync != nil, environment.account.syncInterval != nil else { return }
        Task { [weak self] in await self?.syncNow() }
    }

    /// Baja lo que cambió en la cuenta, lo junta con lo de acá y sube lo que cambió acá. Si ya hay una
    /// pasada en curso, espera a que termine y a la siguiente.
    public func syncNow() async {
        guard let sync = accountSync else { return }
        if let running = sync.task {
            sync.again = true
            await running.value
            return
        }
        let task = Task { [weak self] in
            // Hasta tres pasadas seguidas: si algo sigue cambiando, lo toma la próxima vuelta.
            var passes = 0
            repeat {
                sync.again = false
                passes += 1
                guard let self, self.accountSync === sync else { return }
                await self.syncPass(sync)
            } while sync.again && passes < 3
        }
        sync.task = task
        await task.value
        sync.task = nil
    }

    func syncPass(_ sync: AccountSync) async {
        sync.localSessions = Set(projects.flatMap(\.allSessions).filter { $0.elsewhere == nil }.map(\.id))
        let saveProjects = saves(AppSettings.saveProjectsKey)
        do {
            if sync.state.tabsRead != true { readTabOrders(sync) }
            readNewSettings(sync)
            if sync.state.reapply == true { reapplyDocuments(sync) }
            await loadRemotes(sync)
            for attempt in 1...3 {
                try await pullProjects(sync)
                reconcileProjects(sync)
                // Sin «Proyectos y ajustes», esta computadora recibe los cambios de las otras pero no manda los suyos.
                guard saveProjects else { break }
                do {
                    try await pushProjects(sync)
                    break
                } catch AccountAPIError.conflict {
                    // Otra computadora escribió primero: se baja lo suyo, se junta y se vuelve a intentar.
                    if attempt == 3 { sync.again = true }
                }
            }
            sync.problem = nil
            account.syncAnswered()
            do {
                try await syncLeases(sync)
                try await syncFiles(sync)
            } catch AccountAPIError.conflict {
                // Otra computadora cambió lo mismo: la próxima pasada lo lee y lo vuelve a ver.
                sync.again = true
            }
            await noticeNewComputers(sync)
        } catch AccountAPIError.offline {
            sync.problem = AccountAPIError.offline.message
        } catch {
            sync.problem = (error as? AccountAPIError)?.message ?? error.localizedDescription
            account.syncFailed(error)
        }
        let rejected = await sync.objects.rejectedCount
        guard accountSync === sync else { return }
        account.rejectedItems = rejected
        account.syncStatus = sync.problem.map { .problem($0) } ?? .upToDate(environment.now())
        sync.save()
    }

    /// «Qué se guarda»: si esta computadora guarda eso en la cuenta (de entrada, todo).
    func saves(_ key: String) -> Bool {
        environment.defaults.object(forKey: key) as? Bool ?? true
    }

    /// Una computadora nueva pidió entrar: además del pedido en Ajustes › Cuenta, un aviso del sistema que
    /// abre esa pestaña. Se mira cada minuto como mucho.
    func noticeNewComputers(_ sync: AccountSync) async {
        let now = environment.now()
        guard now.timeIntervalSince(sync.lastAccountRefresh ?? .distantPast) >= 60 else { return }
        sync.lastAccountRefresh = now
        await account.refresh()
        for invite in account.invites where !sync.notifiedInvites.contains(invite.id) {
            sync.notifiedInvites.insert(invite.id)
            environment.notifier.post(sessionId: Self.accountNotificationId, title: String(localized: "Una computadora quiere entrar a tu cuenta"),
                                      subtitle: "", body: String(localized: "Si fuiste vos, aprobala en Ajustes › Cuenta con el código que te muestra."),
                                      kind: .info)
        }
        // Se pidió borrar la cuenta (S7 de docs/specs/seguridad-cuenta.md): se avisa una vez en cada computadora.
        if let due = account.info?.deletionDueAt {
            if sync.state.deletionNotice != due {
                sync.state.deletionNotice = due
                environment.notifier.post(sessionId: Self.accountNotificationId,
                                          title: String(localized: "Tu cuenta se va a borrar el \(AccountModel.dateText(due))"),
                                          subtitle: "", body: String(localized: "Si no lo pediste vos, cancelalo en Ajustes › Cuenta."), kind: .info)
            }
        } else if account.info != nil {
            sync.state.deletionNotice = nil
        }
        // Una que entró (aprobada desde otra o con el kit): si no fuiste vos, la sacás.
        // Con la lista ya cargada (si no, todas parecerían nuevas la próxima vez).
        guard account.devices.contains(where: \.current) else { return }
        let others = account.devices.filter { $0.approved && !$0.current }
        if let known = sync.state.knownComputers {
            for device in others where !known.contains(Self.ref(device.id)) {
                let body = device.via == "kit"
                    ? String(localized: "«\(device.name)» entró con el kit de recuperación. Si no fuiste vos, sacala en Ajustes › Cuenta y hacé un kit nuevo.")
                    : String(localized: "«\(device.name)» la aprobó otra de tus computadoras. Si no fuiste vos, sacala en Ajustes › Cuenta.")
                environment.notifier.post(sessionId: Self.accountNotificationId, title: String(localized: "Entró una computadora nueva a tu cuenta"),
                                          subtitle: "", body: body, kind: .info)
            }
        }
        sync.state.knownComputers = Set(others.map { Self.ref($0.id) })
    }

    /// Los avisos de la cuenta (no de una sesión) llevan este id: tocarlos abre Ajustes › Cuenta.
    static let accountNotificationId = UUID(uuidString: "A0C0C0A0-0000-4000-8000-000000000001")!

    func openAccountSettings() {
        UserDefaults.standard.set(SettingsTab.account.rawValue, forKey: SettingsTab.key)
        NSApp?.activate(ignoringOtherApps: true)
        NSApp?.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }

    /// Al salir de la cuenta (D, 23/11/2026): se quitan las sesiones que viven en otras computadoras y el
    /// historial que se bajó de ellas. Del estado de la sincronización se saca lo que es de las otras (sus
    /// sesiones, los proyectos que no están acá, lo que se bajó), y lo de esta queda: al volver a entrar se
    /// aplica de nuevo, se baja lo de las otras y nada se marca como quitado.
    func forgetOtherComputers(_ sync: AccountSync) {
        let away = projects.flatMap(\.allSessions).filter { $0.elsewhere != nil }.map(\.id)
        let gone = Set(away)
        for project in projects where project.allSessions.contains(where: { gone.contains($0.id) }) || project.branches.contains(where: { $0.absent == true }) {
            projects.updateProject(project.id) { project in
                for index in project.branches.indices { project.branches[index].sessions.removeAll { gone.contains($0.id) } }
                project.branches.removeAll { $0.absent == true && $0.sessions.isEmpty }
            }
            if let updated = self.project(project.id) {
                sync.state.known[Self.ref(project.id)] = ProjectSync.entities(in: localValues(updated, sync))
            }
        }
        for id in away {
            runtimes[id] = nil
            for url in [history.jsonlURL(id), history.markdownURL(id), history.fullURL(id), history.segmentsURL(id)] {
                try? FileManager.default.removeItem(at: url)
            }
            historyVersions[id, default: 0] += 1
        }
        if !away.isEmpty { sync.state.reapply = true }
        let mine = Set(projects.flatMap(\.allSessions).map { Self.ref($0.id) })
        let refetch = scrubOtherComputers(sync, keeping: mine)
        sync.save()
        saveNow()
        // Que se vuelva a bajar al volver a entrar: los documentos sin lo de las otras y lo que se olvidó.
        let objects = sync.objects
        let files = sync.files
        let uploaded = Set((sync.state.transfers ?? [:]).keys)
        let here = Set(projects.map { Self.ref($0.id) })
        Task {
            await files.forget { key in
                let parts = key.split(separator: "/")
                return parts.count >= 2 && !mine.contains(String(parts[1]))
            }
            for ref in refetch { await objects.forgetContent(.project, ref) }
            await objects.forget { entry in
                switch entry.kind {
                case .history: !mine.contains(String(entry.ref.prefix { $0 != "/" }))
                case .conversation: !mine.contains(entry.seen?.meta["session"] ?? "")
                case .transfer: !uploaded.contains(entry.ref)
                case .project: refetch.contains(entry.ref) && !here.contains(entry.ref)
                default: false
                }
            }
        }
    }

    /// Saca del estado guardado lo que es de otras computadoras (`docs/specs/seguridad-cuenta.md`, A5): los
    /// campos de sus sesiones, los proyectos que no están acá y los pedidos. Borra las copias del historial que
    /// se pisó y las copias del estado, que guardan sesiones de las otras. Devuelve los documentos que hay que
    /// volver a bajar.
    func scrubOtherComputers(_ sync: AccountSync, keeping mine: Set<String>) -> Set<String> {
        var refetch: Set<String> = []
        for (ref, document) in sync.state.documents {
            guard let id = UUID(uuidString: ref), project(id) != nil else {
                sync.state.documents[ref] = nil
                refetch.insert(ref)
                continue
            }
            // «session/<id>/<campo>» de una sesión que no está acá.
            let foreign = { (key: String) -> Bool in
                let parts = key.split(separator: "/", maxSplits: 2)
                return parts.count == 3 && parts[0] == "session" && !mine.contains(String(parts[1]))
            }
            guard document.fields.keys.contains(where: foreign) else { continue }
            var scrubbed = document
            scrubbed.removeFields(where: foreign)
            sync.state.documents[ref] = scrubbed
            refetch.insert(ref)
        }
        sync.state.requested = nil
        let fm = FileManager.default
        let backups = environment.paths.backupsDir
        try? fm.removeItem(at: backups.appendingPathComponent("history", isDirectory: true))
        try? fm.removeItem(at: accountInstallBackupsDir)
        for name in (try? fm.contentsOfDirectory(atPath: backups.path)) ?? [] where name.hasPrefix("state-") && name.hasSuffix(".json") {
            try? fm.removeItem(at: backups.appendingPathComponent(name))
        }
        sync.state.lastBackup = nil
        return refetch
    }

    /// Después de volver a entrar: se anota lo que cambió acá mientras tanto y se aplica lo de la cuenta.
    func reapplyDocuments(_ sync: AccountSync) {
        let now = environment.now()
        for ref in sync.state.documents.keys.sorted() {
            guard let id = UUID(uuidString: ref), let local = project(id) else { continue }
            captureProject(local, sync, now: now)
            applyDocument(ref, sync)
        }
        sync.state.reapply = nil
        refreshAwayProjects()
    }

    /// La primera pasada de una versión que conoce el orden de las pestañas: toma el que las otras
    /// computadoras ya habían mandado. Si no, parecería que acá volviste al orden por rama y se borraría.
    func readTabOrders(_ sync: AccountSync) {
        for (ref, document) in sync.state.documents {
            guard let id = UUID(uuidString: ref), let local = project(id), !ProjectTabs.hasManualOrder(local) else { continue }
            let updated = ProjectSync.applyTabs(document.values, to: local)
            guard updated != local else { continue }
            projects.updateProject(id) { $0 = updated }
            scheduleSave()
        }
        sync.state.tabsRead = true
    }

    /// Una versión anterior guarda que una sesión es una segunda opinión, pero no la deja en solo lectura. Se mira al
    /// abrir, antes de que se pueda lanzar algo: la primera pasada llega después. No importa de qué cuenta sea lo
    /// guardado, porque solo restringe.
    func readSecondOpinions() {
        for (ref, document) in ProjectSyncState.load(environment.paths.syncDir.appendingPathComponent("projects.json"))?.documents ?? [:] {
            guard let id = UUID(uuidString: ref) else { continue }
            projects.updateProject(id) { $0 = ProjectSync.applyOpinions(document.values, to: $0) }
        }
    }

    // MARK: - Bajar y aplicar

    func pullProjects(_ sync: AccountSync) async throws {
        let (changes, _) = try await sync.objects.pull()
        var arrived: [(ref: String, document: SyncDocument)] = []
        for change in changes where change.kind == .project && change.head != nil && !change.isDeleted {
            let fetched = FetchedData()
            do {
                try await sync.objects.fetch(.project, change.ref) { content in
                    if case .whole(let data) = content { fetched.value = data }
                }
            } catch SyncError.stale {
                sync.again = true
                continue
            } catch is SyncError {
                // No pasó la verificación: no se usa.
                continue
            }
            guard let data = fetched.value, let remote = try? SyncDocument.decode(data), ProjectSync.isPlainId(change.ref) else { continue }
            arrived.append((change.ref, remote))
        }
        let settings = changes.contains { $0.kind == .settings && $0.ref == Self.settingsRef && $0.head != nil && !$0.isDeleted }
            ? try await fetchSettings(sync) : nil
        // De acá en adelante no se espera nada: lo que cambies acá no se puede meter en el medio.
        let now = environment.now()
        if let settings { mergeSettings(settings, sync, now: now) }
        var touched: [String] = []
        for (ref, remote) in arrived {
            // Primero se anota lo que cambió acá, así lo que llega no lo pisa.
            if let id = UUID(uuidString: ref), let local = project(id) { captureProject(local, sync, now: now) }
            sync.clock.observe(remote, now: now)
            let current = sync.state.documents[ref] ?? SyncDocument()
            let merged = current.merged(with: remote, now: now)
            guard merged != current else { continue }
            sync.state.documents[ref] = merged
            touched.append(ref)
        }
        guard !touched.isEmpty else { return }
        backUpState(sync)
        for ref in touched { applyDocument(ref, sync) }
        refreshAwayProjects()
    }

    /// Lo que dice la cuenta de un proyecto que está acá: cambios, ramas y sesiones nuevas o quitadas, o
    /// que se quitó o se juntó con otro.
    func applyDocument(_ ref: String, _ sync: AccountSync) {
        guard let id = UUID(uuidString: ref), let local = project(id), let document = sync.state.documents[ref] else { return }
        let values = document.values
        if values["removed"] == .bool(true) {
            if let target = values["merged"]?.string, target != ref {
                // Se juntó con otro: si ese todavía no llegó, se espera (nunca se quita por eso).
                if let targetId = UUID(uuidString: target), sync.state.documents[target] != nil {
                    adoptProject(local, into: targetId, sync)
                }
            } else {
                dropSyncedProject(id, sync)
            }
            return
        }
        guard let applied = ProjectSync.apply(values, to: local, id: id, path: local.path, home: environment.home.path,
                                              device: sync.device) else { return }
        let updated = ProjectSync.withoutRepeated(applied, local: local, others: projects.filter { $0.id != id })
        replaceSyncedProject(local, with: updated)
        sync.state.known[ref] = ProjectSync.entities(in: localValues(updated, sync))
    }

    /// Los proyectos de la cuenta que son el mismo repo que uno de acá (o «Terminales») se juntan (D-S3).
    func reconcileProjects(_ sync: AccountSync) {
        for (ref, document) in sync.state.documents.sorted(by: { $0.key < $1.key }) {
            guard let id = UUID(uuidString: ref), project(id) == nil else { continue }
            let values = document.values
            guard values["removed"] != .bool(true) else { continue }
            let keys = ProjectSync.matchKeys(values)
            guard !keys.isEmpty,
                  let local = projects.first(where: { !keys.isDisjoint(with: ProjectSync.matchKeys(localValues($0, sync))) })
            else { continue }
            mergeProjects(local: local, remote: id, sync)
        }
        refreshAwayProjects()
    }

    func mergeProjects(local: Project, remote: UUID, _ sync: AccountSync) {
        let localRef = Self.ref(local.id), remoteRef = Self.ref(remote)
        guard var theirs = sync.state.documents[remoteRef] else { return }
        let now = environment.now()
        let existed = sync.state.documents[localRef] != nil
        var mine = sync.state.documents[localRef] ?? SyncDocument()
        mine.set(changes(of: local, for: mine, sync), clock: &sync.clock, now: now, once: ProjectSync.isSetOnce)
        if ProjectSync.keeps(remote, over: local.id) {
            theirs.set(ProjectSync.fold(mine.values, into: theirs.values), clock: &sync.clock, now: now, once: ProjectSync.isSetOnce)
            sync.state.documents[remoteRef] = theirs
            sync.state.pending.insert(remoteRef)
            if existed {
                mine.set(["removed": true, "merged": .string(remoteRef)], clock: &sync.clock, now: now)
                sync.state.documents[localRef] = mine
                sync.state.pending.insert(localRef)
            } else {
                sync.state.documents[localRef] = nil
            }
            adoptProject(local, into: remote, sync)
        } else {
            mine.set(ProjectSync.fold(theirs.values, into: mine.values), clock: &sync.clock, now: now, once: ProjectSync.isSetOnce)
            sync.state.documents[localRef] = mine
            theirs.set(["removed": true, "merged": .string(localRef)], clock: &sync.clock, now: now)
            sync.state.documents[remoteRef] = theirs
            sync.state.pending.formUnion([localRef, remoteRef])
            applyDocument(localRef, sync)
        }
    }

    /// El proyecto de acá pasa a ser el de la cuenta en el que se juntó (otro id, y sus ramas con los
    /// ids de las de allá). Lo que corre sigue corriendo.
    func adoptProject(_ local: Project, into target: UUID, _ sync: AccountSync) {
        guard let document = sync.state.documents[Self.ref(target)] else { return }
        guard project(target) == nil else {
            // Ya está acá con ese id (dos carpetas del mismo repo): queda ese, y este se quita.
            dropSyncedProject(local.id, sync)
            return
        }
        let adopted = ProjectSync.adopt(local, into: target, target: document.values, home: environment.home.path, device: sync.device)
        rekeyProject(from: local, to: adopted)
        sync.state.known[Self.ref(local.id)] = nil
        sync.state.local.remove(Self.ref(local.id))
        sync.state.local.insert(Self.ref(target))
        applyDocument(Self.ref(target), sync)
    }

    /// Cambia los ids de un proyecto (y de sus ramas y comandos) en todo lo que el store guarda por id.
    func rekeyProject(from old: Project, to new: Project) {
        guard let index = projects.firstIndex(where: { $0.id == old.id }) else { return }
        var ids: [UUID: UUID] = [old.id: new.id]
        for (a, b) in zip(old.branches, new.branches) where a.id != b.id { ids[a.id] = b.id }
        var commands: [UUID: UUID] = [:]
        for (a, b) in zip(old.commands, new.commands) where a.id != b.id { commands[a.id] = b.id }
        pairs[new.id] = pairs[old.id]
        projects[index] = new
        func map(_ item: SidebarItem?) -> SidebarItem? {
            switch item {
            case .project(let id)?: return .project(ids[id] ?? id)
            case .branch(let id)?: return .branch(ids[id] ?? id)
            default: return item
            }
        }
        if let item = map(selection), item != selection { selection = item }
        expanded = Set(expanded.map { ids[$0] ?? $0 })
        if let last = lastSessionByProject.removeValue(forKey: old.id) { lastSessionByProject[new.id] = last }
        if let head = mainHeads.removeValue(forKey: old.id) { mainHeads[new.id] = head }
        if confirmedHeads.remove(old.id) != nil { confirmedHeads.insert(new.id) }
        repositoryBranches[old.id] = nil
        for run in commandRuns {
            if let id = ids[run.projectId] { run.projectId = id }
            if let id = ids[run.branchId] { run.branchId = id }
            if let id = commands[run.commandId] { run.commandId = id }
        }
        preparationRuns = Dictionary(uniqueKeysWithValues: preparationRuns.map { (ids[$0.key] ?? $0.key, $0.value) })
        remoteOperations = Dictionary(uniqueKeysWithValues: remoteOperations.map { (ids[$0.key] ?? $0.key, $0.value) })
        moveErrands(from: old.id, to: new.id)
        gitGeneration += 1
        scheduleSave()
        refreshGit()
    }

    /// Pone la versión nueva de un proyecto: lo que se quitó en otra computadora se corta acá y lo nuevo
    /// queda listo para abrir.
    func replaceSyncedProject(_ old: Project, with new: Project) {
        guard old != new else { return }
        let sessions = Set(new.allSessions.map(\.id))
        let goneSessions = old.allSessions.map(\.id).filter { !sessions.contains($0) }
        let branches = Set(new.branches.map(\.id))
        let goneBranches = Set(old.branches.map(\.id).filter { !branches.contains($0) })
        terminate(goneSessions)
        for id in goneSessions { history.delete(id) }
        stopRuns { goneBranches.contains($0.branchId) }
        for id in goneBranches { preparationRuns[id] = nil }
        discardRemoteOperations { goneBranches.contains($0) }
        for session in new.allSessions where runtimes[session.id] == nil {
            runtimes[session.id] = SessionRuntime(sessionId: session.id, kind: session.kind)
        }
        // Lo que se archivó en otra computadora también se cierra acá: sin pestaña, seguiría corriendo escondido.
        let wereOpen = Set(old.allSessions.filter { !$0.isArchived }.map(\.id))
        let archived = new.allSessions.filter { $0.isArchived && wereOpen.contains($0.id) }.map(\.id)
        let survivor = besideSurvivor(removing: goneSessions + archived)
        projects.updateProject(new.id) { $0 = new }
        for id in archived { stopArchived(id) }
        keepDrafts(of: old, gone: Set(goneSessions))
        switch selection {
        case .session(let id)? where goneSessions.contains(id): select(survivor.map { .session($0) } ?? .project(new.id))
        case .session(let id)? where archived.contains(id):
            let name = sessionContext(id)?.session.name ?? ""
            select(survivor.map { .session($0) } ?? sessionContext(id).map { .branch($0.branch.id) })
            showNotice(String(localized: "Archivaste «\(name)» en otra computadora"))
        case .branch(let id)? where goneBranches.contains(id): select(.project(new.id))
        default: break
        }
        expanded.subtract(goneBranches)
        if old.branches.map(\.id) != new.branches.map(\.id) || old.branches.map(\.worktreePath) != new.branches.map(\.worktreePath) {
            gitGeneration += 1
            refreshGit()
        }
        scheduleSave()
    }

    /// Se quitó en otra computadora.
    func dropSyncedProject(_ id: UUID, _ sync: AccountSync) {
        sync.state.known[Self.ref(id)] = nil
        sync.state.local.remove(Self.ref(id))
        guard let index = projects.firstIndex(where: { $0.id == id }), !projects[index].isScratch else { return }
        let project = projects[index]
        terminate(project.allSessions.map(\.id))
        stopRuns { $0.projectId == id }
        let branchIds = Set(project.branches.map(\.id))
        discardRemoteOperations { branchIds.contains($0) }
        let selectionWasInside = projects.contains(selection, inProject: id)
        projects.remove(at: index)
        keepDrafts(of: project, gone: Set(project.allSessions.map(\.id)))
        if selectionWasInside { select(nil) }
        scheduleSave()
    }

    /// Lo que escribiste acá y el agente no recibió, en sesiones que quitaste desde otra computadora: queda en una
    /// archivada nueva, sin la conversación, en su rama (o en «Terminales» si el proyecto tampoco está). Es de fondo,
    /// así que lo cuenta un aviso.
    private func keepDrafts(of project: Project, gone: Set<UUID>) {
        for branch in project.branches {
            for var session in branch.sessions where gone.contains(session.id) {
                session.keepPromptAsDraft()
                let left = self.project(project.id)?.branches
                // Una archivada que nunca se abrió ya era solo el borrador: si la quitás, no vuelve.
                guard let draft = session.recoveredDraft, !session.isArchived || session.lastLaunchedAt != nil,
                      let place = left?.first(where: { $0.id == branch.id }) ?? left?.first ?? projects.scratch?.branches.first,
                      let home = branchContext(place.id)?.project else { continue }
                let now = environment.now()
                let kept = Session(name: session.name, kind: session.kind, createdAt: now, archivedAt: now, autoNamed: session.autoNamed,
                                   recoveredDraft: draft, tabOrder: projects.takeTabOrder(in: home.id), start: session.start)
                projects.updateBranch(place.id) { $0.sessions.append(kept) }
                runtimes[kept.id] = SessionRuntime(sessionId: kept.id, kind: kept.kind)
                // Con el id de la rama: al tocarlo se abre ahí, donde están las archivadas.
                environment.notifier.post(sessionId: place.id, title: String(localized: "Guardé un borrador que no se envió"), subtitle: home.name,
                                          body: String(localized: "«\(session.name)» ya no está en esta computadora. Lo que habías escrito quedó en las archivadas de «\(home.isScratch ? home.name : place.name)»."),
                                          kind: .info)
            }
        }
    }

    // MARK: - Subir

    /// Anota en el documento lo que cambió acá en un proyecto. Lo que había acá y ya no está se quitó
    /// acá: se marca para que se quite en todas.
    func captureProject(_ project: Project, _ sync: AccountSync, now: Date) {
        let ref = Self.ref(project.id)
        var document = sync.state.documents[ref] ?? SyncDocument()
        let values = changes(of: project, for: document, sync)
        let live = ProjectSync.entities(in: values)
        let gone = (sync.state.known[ref] ?? []).subtracting(live)
        if document.set(values.merging(ProjectSync.removals(gone)) { $1 }, clock: &sync.clock, now: now, once: ProjectSync.isSetOnce)
            || sync.state.documents[ref] == nil {
            sync.state.pending.insert(ref)
        }
        sync.state.documents[ref] = document
        sync.state.known[ref] = live
    }

    func pushProjects(_ sync: AccountSync) async throws {
        let now = environment.now()
        try await pushSettings(sync, now: now)
        for project in projects { captureProject(project, sync, now: now) }
        // Los proyectos que quitaste acá se quitan en todas.
        let here = Set(projects.map { Self.ref($0.id) })
        for ref in sync.state.local.subtracting(here) {
            guard var document = sync.state.documents[ref], document.values["removed"] != .bool(true) else { continue }
            document.set(["removed": true], clock: &sync.clock, now: now)
            sync.state.documents[ref] = document
            sync.state.known[ref] = nil
            sync.state.pending.insert(ref)
        }
        sync.state.local = here
        // Primero los que quedan, después los que se quitaron o se juntaron en otro: así nunca llega
        // «se juntó en X» antes que X.
        let order = sync.state.pending.sorted { a, b in
            let removed = { (ref: String) in sync.state.documents[ref]?.values["removed"] == .bool(true) }
            return (removed(a) ? 1 : 0, a) < (removed(b) ? 1 : 0, b)
        }
        for ref in order {
            guard var document = sync.state.documents[ref] else {
                sync.state.pending.remove(ref)
                continue
            }
            // Si llegó algo de otra computadora que no se pudo bajar, primero hay que bajarlo y juntarlo
            // (en la próxima pasada).
            if let entry = await sync.objects.entry(.project, ref), entry.have != entry.seen { continue }
            document.compact(now: now)
            sync.state.documents[ref] = document
            try await sync.objects.replace(.project, ref, content: try document.encoded())
            sync.state.pending.remove(ref)
        }
    }

    // MARK: - Ajustes (D-S2)

    static let settingsRef = "settings"

    /// Los que viajan: apariencia, la terminal, historial y agentes, y los avisos. Las
    /// actualizaciones, el editor, la vista y la carpeta de «Seguir en otro dispositivo» quedan en cada una.
    static let syncedSettings = [
        AppAppearance.key,
        TerminalPreferences.fontNameKey, TerminalPreferences.fontSizeKey, TerminalPreferences.cursorKey,
        TerminalPreferences.themeKey, TerminalPreferences.optionKeyKey,
        AppSettings.claudeInlineKey, AppSettings.historyHintKey, AppSettings.showClaudeUsageKey,
        AppSettings.notificationSoundKey,
        AppSettings.longCommandsKey,
    ]

    /// Solo los que elegiste a mano: los de fábrica de una computadora recién sumada no pisan los tuyos.
    func localSettings() -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for key in Self.syncedSettings {
            if let value = environment.defaults.object(forKey: key) { values[key] = JSONValue(any: value) }
        }
        return values
    }

    func fetchSettings(_ sync: AccountSync) async throws -> SyncDocument? {
        let fetched = FetchedData()
        do {
            try await sync.objects.fetch(.settings, Self.settingsRef) { content in
                if case .whole(let data) = content { fetched.value = data }
            }
        } catch SyncError.stale {
            sync.again = true
            return nil
        } catch is SyncError {
            return nil
        }
        return fetched.value.flatMap { try? SyncDocument.decode($0) }
    }

    func mergeSettings(_ remote: SyncDocument, _ sync: AccountSync, now: Date) {
        sync.clock.observe(remote, now: now)
        var current = sync.state.settings
        // La primera vez gana lo de la cuenta; después, primero se anota lo que cambió acá.
        if current != nil { captureSettings(sync, now: now) }
        current = sync.state.settings
        let merged = (current ?? SyncDocument()).merged(with: remote, now: now)
        sync.state.settings = merged
        for key in Self.syncedSettings {
            guard let value = merged.values[key] else { continue }
            let local = environment.defaults.object(forKey: key).map(JSONValue.init(any:))
            guard local != value else { continue }
            if value == .null { environment.defaults.removeObject(forKey: key) } else { Self.setting(value).map { environment.defaults.set($0, forKey: key) } }
        }
    }

    /// Un ajuste que se puede guardar: los de Havebee son un texto, un número o un sí o no. Con una lista que trae un
    /// vacío adentro, `UserDefaults` cierra la app.
    static func setting(_ value: JSONValue) -> Any? {
        switch value {
        case .string(let text): text.utf8.count <= 4096 ? text : nil
        case .number(let number): number.isFinite ? number : nil
        case .bool(let flag): flag
        case .array, .object, .null: nil
        }
    }

    /// Los ajustes que llegaron antes de que esta versión los conociera. `mergeSettings` no alcanza: corre solo cuando
    /// el documento cambia. Lo que ya elegiste acá queda.
    func readNewSettings(_ sync: AccountSync) {
        let synced = Set(Self.syncedSettings)
        guard sync.state.settingsRead != synced else { return }
        for key in synced.subtracting(sync.state.settingsRead ?? []) where environment.defaults.object(forKey: key) == nil {
            guard let value = sync.state.settings?.values[key].flatMap(Self.setting) else { continue }
            environment.defaults.set(value, forKey: key)
        }
        sync.state.settingsRead = synced
    }

    func captureSettings(_ sync: AccountSync, now: Date) {
        var document = sync.state.settings ?? SyncDocument()
        if document.set(localSettings(), clock: &sync.clock, now: now) || sync.state.settings == nil {
            sync.state.settingsPending = true
        }
        sync.state.settings = document
    }

    func pushSettings(_ sync: AccountSync, now: Date) async throws {
        captureSettings(sync, now: now)
        guard sync.state.settingsPending == true, let document = sync.state.settings else { return }
        if let entry = await sync.objects.entry(.settings, Self.settingsRef), entry.have != entry.seen { return }
        try await sync.objects.replace(.settings, Self.settingsRef, content: try document.encoded())
        sync.state.settingsPending = nil
    }

    // MARK: - Historial y conversaciones (S3)

    /// Las conversaciones de las sesiones sin usar hace más de esto se sacan de la cuenta (D4).
    static let conversationAge: TimeInterval = 14 * 86_400
    /// Mientras el agente trabaja, su conversación se sube como mucho cada tanto.
    static let workingUploadInterval: TimeInterval = 300
    /// Los archivos del historial de cada sesión: `<sesión>/<esto>` en la cuenta, `<SESIÓN>.<esto>` acá.
    nonisolated static let historySuffixes = ["jsonl", "md", "full.jsonl", "segments.json"]

    func syncFiles(_ sync: AccountSync) async throws {
        let now = environment.now()
        let mine = projects.flatMap(\.allSessions).filter { $0.elsewhere == nil }
        let recent = Set(mine.filter { now.timeIntervalSince($0.lastActivityAt ?? $0.lastLaunchedAt ?? $0.createdAt) < Self.conversationAge }
            .map(\.id))
        // La conversación de una sesión que está trabajando sube al terminar el turno (o cada 5 minutos).
        let waiting = Set(recent.filter { id in
            runtimes[id]?.status == .working
                && now.timeIntervalSince(sync.conversationUploads[id] ?? .distantPast) < Self.workingUploadInterval
        })
        let historyDir = environment.paths.historyDir
        let agents = environment.agents
        let cache = sync.conversations
        var directories: [UUID: String] = [:]
        for project in projects {
            for branch in project.branches {
                for session in branch.sessions { directories[session.id] = project.directory(for: branch) }
            }
        }
        // «Qué se guarda»: lo que se desmarcó no sube, y lo que ya estaba se saca de la cuenta (abajo).
        let saveHistory = saves(AppSettings.saveHistoryKey)
        let saveConversations = saves(AppSettings.saveConversationsKey)
        let conversations = saveConversations ? recent.subtracting(waiting) : []
        var (files, found) = await Task.detached { () -> ([SyncedFile], [String: [ConversationLocation]]) in
            Self.filesToUpload(mine, recent: conversations, directories: directories, historyDir: historyDir,
                               agents: agents, cache: cache)
        }.value
        if !saveHistory { files.removeAll { $0.kind == .history } }
        sync.conversations = found
        var pending: [SyncedFile] = []
        for file in files where await sync.files.needsUpload(file) { pending.append(file) }
        if !pending.isEmpty { account.syncStatus = .saving(done: 0, total: pending.count) }
        var conversationsStopped = false
        var historyStopped = false
        for (index, file) in pending.enumerated() {
            if file.bulk ? conversationsStopped : historyStopped { continue }
            account.syncStatus = .saving(done: index, total: pending.count)
            do {
                try await uploadFreeingSpace(file, sync)
                if file.kind == .conversation, let id = file.meta["session"].flatMap(UUID.init(uuidString:)) {
                    sync.conversationUploads[id] = now
                }
            } catch let error as AccountAPIError where ["server_full", "quota_exceeded", "too_many_objects"].contains(error.code) {
                // Sin lugar: se frenan las conversaciones; el historial sigue mientras haya.
                if file.bulk {
                    conversationsStopped = true
                } else {
                    historyStopped = true
                }
                sync.problem = error.message
            }
        }
        let current = Set(files.filter { $0.kind == .conversation }.map(\.ref))
        let skipped = saveConversations ? Set(waiting.map(Self.ref)) : []
        try await pruneFiles(sync, mine: Set(mine.map { Self.ref($0.id) }), keep: current, skipped: skipped, history: saveHistory)
        try await downloadHistory(sync)
    }

    /// El historial de todas las sesiones de acá y la conversación de las de `recent`. Toca el disco.
    nonisolated static func filesToUpload(_ sessions: [Session], recent: Set<UUID>, directories: [UUID: String], historyDir: URL,
                                          agents: AgentStorage, cache: [String: [ConversationLocation]])
        -> ([SyncedFile], [String: [ConversationLocation]]) {
        let fm = FileManager.default
        var files: [SyncedFile] = []
        var found: [String: [ConversationLocation]] = [:]
        for session in sessions {
            let id = session.id.uuidString.lowercased()
            for suffix in historySuffixes {
                let url = historyDir.appendingPathComponent("\(session.id.uuidString).\(suffix)")
                guard fm.fileExists(atPath: url.path) else { continue }
                files.append(SyncedFile(kind: .history, ref: "\(id)/\(suffix)", url: url, meta: ["session": id]))
            }
            guard recent.contains(session.id), let conversation = session.agentSessionId, !conversation.isEmpty else { continue }
            let key = "\(id)|\(conversation)"
            var locations = cache[key] ?? []
            if locations.isEmpty || locations.contains(where: { !fm.fileExists(atPath: $0.url.path) }) {
                locations = HandoffExporter.conversationLocations(session, agents: agents)
            }
            found[key] = locations
            for location in locations {
                // La carpeta donde trabajaba: «Seguir igual» la cambia por la de la otra computadora.
                var meta = ["session": id, "agent": session.kind.rawValue]
                meta["directory"] = directories[session.id]
                files.append(SyncedFile(kind: .conversation, ref: "\(location.place.rawValue)/\(location.path)", url: location.url,
                                        meta: meta, bulk: true))
            }
        }
        // Primero el historial: si falta lugar, es lo que no se pierde.
        return (files.sorted { !$0.bulk && $1.bulk }, found)
    }

    /// Si la cuenta está llena, se sacan las conversaciones más viejas de esta computadora y se vuelve
    /// a intentar. El historial y la configuración no se sacan nunca.
    func uploadFreeingSpace(_ file: SyncedFile, _ sync: AccountSync) async throws {
        try await freeingSpace(sync, except: file.ref) { try await sync.files.upload(file) }
    }

    func freeingSpace(_ sync: AccountSync, except ref: String = "", _ write: () async throws -> Void) async throws {
        for _ in 0..<10 {
            do {
                try await write()
                return
            } catch let error as AccountAPIError where error.code == "quota_exceeded" || error.code == "too_many_objects" {
                guard try await freeOldestConversation(sync, except: ref) else { throw error }
            }
        }
    }

    func freeOldestConversation(_ sync: AccountSync, except ref: String) async throws -> Bool {
        var used: [String: Date] = [:]
        for session in projects.flatMap(\.allSessions) where session.elsewhere == nil {
            used[Self.ref(session.id)] = session.lastActivityAt ?? session.lastLaunchedAt ?? session.createdAt
        }
        let oldest = await sync.objects.known(.conversation)
            .filter { $0.ref != ref && used[$0.seen?.meta["session"] ?? ""] != nil }
            .min { (used[$0.seen?.meta["session"] ?? ""] ?? .distantPast, $0.ref) < (used[$1.seen?.meta["session"] ?? ""] ?? .distantPast, $1.ref) }
        guard let oldest else { return false }
        try await sync.files.delete(.conversation, oldest.ref)
        return true
    }

    /// Saca de la cuenta las conversaciones de las sesiones de acá que ya no van (sin usar hace 14 días, o
    /// de una conversación anterior) y todo lo de las sesiones que se quitaron. En la computadora queda todo.
    func pruneFiles(_ sync: AccountSync, mine: Set<String>, keep: Set<String>, skipped: Set<String>, history: Bool = true) async throws {
        let removed = removedSessions(sync)
        for entry in await sync.objects.known(.conversation) {
            guard let session = entry.seen?.meta["session"], !skipped.contains(session) else { continue }
            if removed.contains(session) || (mine.contains(session) && !keep.contains(entry.ref)) {
                try await sync.files.delete(.conversation, entry.ref)
            }
        }
        for entry in await sync.objects.known(.history) {
            let session = entry.seen?.meta["session"] ?? String(entry.ref.prefix { $0 != "/" })
            if removed.contains(session) || (!history && mine.contains(session)) { try await sync.files.delete(.history, entry.ref) }
        }
        for entry in await sync.objects.known(.lease) where removed.contains(entry.ref) {
            try await sync.objects.delete(.lease, entry.ref)
            sync.state.leases?[entry.ref] = nil
        }
    }

    /// Las sesiones que se quitaron (con su marca en el proyecto, o en un proyecto quitado).
    func removedSessions(_ sync: AccountSync) -> Set<String> {
        var removed: Set<String> = []
        for document in sync.state.documents.values {
            let values = document.values
            let projectGone = values["removed"] == .bool(true) && values["merged"] == nil
            for (key, value) in values where key.hasPrefix("session/") {
                let parts = key.split(separator: "/")
                guard parts.count == 3 else { continue }
                if projectGone || (parts[2] == "removed" && value == .bool(true)) { removed.insert(String(parts[1])) }
            }
        }
        return removed
    }

    /// El historial de las sesiones que viven en otra computadora, para verlo acá.
    func downloadHistory(_ sync: AccountSync) async throws {
        let elsewhere = Set(projects.flatMap(\.allSessions).filter { $0.elsewhere != nil }.map { Self.ref($0.id) })
        guard !elsewhere.isEmpty else { return }
        let historyDir = environment.paths.historyDir
        for entry in await sync.objects.known(.history) where entry.have != entry.seen {
            let parts = entry.ref.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2, elsewhere.contains(parts[0]), Self.historySuffixes.contains(parts[1]),
                  let id = UUID(uuidString: parts[0]), !history.isDeleted(id) else { continue }
            do {
                let url = historyDir.appendingPathComponent("\(id.uuidString).\(parts[1])")
                if try await sync.files.download(.history, entry.ref, to: url) { historyVersions[id, default: 0] += 1 }
            } catch SyncError.stale {
                sync.again = true
            } catch is SyncError {
                // No pasó la verificación: no se usa.
            }
        }
    }

    // MARK: - Proyectos que no están acá

    func refreshAwayProjects() {
        guard let sync = accountSync else {
            if !awayProjects.isEmpty { awayProjects = [] }
            return
        }
        let home = environment.home.path
        let away = sync.state.documents.compactMap { ref, document -> AwayProject? in
            guard let id = UUID(uuidString: ref), project(id) == nil, !sync.state.hidden.contains(ref) else { return nil }
            let values = document.values
            guard values["removed"] != .bool(true), values["scratch"] != .bool(true), let name = values["name"]?.string else { return nil }
            let sessions = ProjectSync.entities(in: values).filter { $0.hasPrefix("session/") }.count
            return AwayProject(id: id, name: name, color: values["color"]?.string.flatMap(TintColor.init(rawValue:)),
                               remote: values["remotes"]?.stringArray?.first,
                               folder: ProjectSync.absolute(values["folder"]?.string ?? "~/\(name)", home: home), sessions: sessions)
        }
        .sorted { ($0.name.localizedLowercase, $0.id.uuidString) < ($1.name.localizedLowercase, $1.id.uuidString) }
        if away != awayProjects { awayProjects = away }
    }

    /// «Ocultar en esta computadora»: deja de aparecer acá, pero sigue en las otras.
    public func hideAwayProject(_ id: UUID) {
        guard let sync = accountSync else { return }
        sync.state.hidden.insert(Self.ref(id))
        sync.save()
        refreshAwayProjects()
    }

    /// «Ya lo tengo…»: el proyecto de la cuenta pasa a estar acá, en esa carpeta.
    public func linkAwayProject(_ id: UUID, at path: String) async {
        guard let sync = accountSync, let document = sync.state.documents[Self.ref(id)] else { return }
        let git = self.git
        let found: MainRepoResolver.Found?
        do {
            found = try await Task.detached { try MainRepoResolver.inspect(path, git: git) }.value
        } catch {
            alertGitProblem(error, folder: path)
            return
        }
        let folder = found?.repo ?? path
        if let existing = projects.first(where: { samePath($0.path, folder) }) {
            // Ya estaba acá con otro id: se junta.
            mergeProjects(local: existing, remote: id, sync)
            refreshAwayProjects()
            sync.state.pending.insert(Self.ref(id))
            await syncNow()
            return
        }
        let blank = Project(id: id, name: document.values["name"]?.string ?? URL(fileURLWithPath: folder).lastPathComponent,
                            path: folder, branches: found?.initialBranch.map { [Branch(name: $0, mode: .main)] } ?? [])
        guard var project = ProjectSync.apply(document.values, to: nil, id: id, path: folder, home: environment.home.path,
                                              device: sync.device) else { return }
        // La rama de la carpeta principal, si en la cuenta no estaba.
        for branch in blank.branches where !project.branches.contains(where: { $0.mode == .main && $0.name == branch.name }) {
            project.branches.insert(branch, at: 0)
        }
        projects.insertRepo(project)
        for session in project.allSessions where runtimes[session.id] == nil {
            runtimes[session.id] = SessionRuntime(sessionId: session.id, kind: session.kind)
        }
        if let head = found?.head { mainHeads[id] = head }
        expanded.formUnion([id] + project.branches.map(\.id))
        sync.state.local.insert(Self.ref(id))
        sync.state.known[Self.ref(id)] = ProjectSync.entities(in: localValues(project, sync))
        sync.state.hidden.remove(Self.ref(id))
        gitGeneration += 1
        refreshAwayProjects()
        scheduleSave()
        select(.project(id))
        if let worktrees = found?.worktrees { syncWorktrees(id, worktrees) }
        refreshGit()
    }

    /// «Clonar»: en la misma carpeta relativa a tu carpeta personal que en la otra computadora.
    public func cloneAwayProject(_ id: UUID) async {
        guard let away = awayProjects.first(where: { $0.id == id }), let remote = away.remote, !cloningAway.contains(id) else { return }
        let folder = away.folder
        // El remoto y la carpeta vienen de otra computadora: nada que git lea como opción, y adentro de tu carpeta.
        guard Handoff.isClonable(remote, allowsLocal: environment.allowsLocalRemotes), Handoff.isProjectFolder(folder, home: environment.home.path) else {
            alert = AppAlert(title: String(localized: "No pude clonar «\(away.name)»"),
                             message: String(localized: "Havebee clona solo por https o ssh, y adentro de tu carpeta personal. Clonalo vos, usá «Ya lo tengo…» y elegí la carpeta."))
            return
        }
        if FileManager.default.fileExists(atPath: folder) {
            alert = AppAlert(title: String(localized: "Ya hay una carpeta ahí"),
                             message: String(localized: "\(folder)\n\nSi es este proyecto, usá «Ya lo tengo…» y elegila."))
            return
        }
        cloningAway.insert(id)
        defer { cloningAway.remove(id) }
        let parent = (folder as NSString).deletingLastPathComponent
        let result = await Task.detached { () -> CommandResult in
            try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            return GitCLI().run(["clone", "--", remote, folder], in: parent, timeout: 1800, network: true)
        }.value
        guard result.ok else {
            alert = AppAlert(title: String(localized: "No pude clonar «\(away.name)»"), message: result.errorMessage)
            return
        }
        await linkAwayProject(id, at: folder)
    }

    // MARK: - Por dentro

    static func ref(_ id: UUID) -> String { id.uuidString.lowercased() }

    func localValues(_ project: Project, _ sync: AccountSync) -> [String: JSONValue] {
        ProjectSync.values(of: project, remotes: sync.remotes[project.path] ?? [], home: environment.home.path, device: sync.device)
    }

    /// Lo que hay que anotar en su documento: lo de acá, y si las pestañas volvieron al orden por rama.
    func changes(of project: Project, for document: SyncDocument, _ sync: AccountSync) -> [String: JSONValue] {
        localValues(project, sync).merging(ProjectSync.tabsReset(of: project, in: document.values)) { $1 }
    }

    /// Lee de git los remotos de los proyectos que todavía no tienen.
    func loadRemotes(_ sync: AccountSync) async {
        let missing = repoProjects.map(\.path).filter { sync.remotes[$0] == nil }
        guard !missing.isEmpty else { return }
        let found = await Task.detached { Dictionary(uniqueKeysWithValues: missing.map { ($0, GitCLI().remoteURLs(in: $0)) }) }.value
        sync.remotes.merge(found) { $1 }
    }

    /// Antes de aplicar cambios de otra computadora se guarda una copia del estado (una por hora como
    /// mucho; quedan las últimas 10).
    func backUpState(_ sync: AccountSync) {
        let now = environment.now()
        if let last = sync.state.lastBackup, now.timeIntervalSince(last) < 3600 { return }
        saveNow()
        let folder = environment.paths.backupsDir
        let source = environment.paths.stateFile
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let target = folder.appendingPathComponent("state-\(formatter.string(from: now)).json")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.copyItem(at: source, to: target)
            sync.state.lastBackup = now
            let copies = try FileManager.default.contentsOfDirectory(atPath: folder.path)
                .filter { $0.hasPrefix("state-") && $0.hasSuffix(".json") }.sorted()
            for name in copies.dropLast(10) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        } catch {
            // Sin copia no se frena la sincronización: el estado sigue guardándose como siempre.
        }
    }
}
