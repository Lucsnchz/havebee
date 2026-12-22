import Foundation
import HiveCore

/// En qué va «Seguir acá» de una sesión que vive en otra computadora.
public enum FollowPhase: Equatable, Sendable {
    /// Se pidió y se espera a la otra.
    case asking(since: Date)
    /// Llegó (o se fue a buscar a la cuenta) y se está instalando.
    case installing
    case failed(String)
}

enum FollowAction: Equatable {
    case request, force, cancel
}

/// Seguir una sesión en otra computadora de la cuenta (`docs/specs/sincronizacion.md`, 3.3 y 4.6): el
/// lease dice quién la tiene; la que la tiene la corta y sube el paquete de la pieza A; la que la pidió lo
/// instala con el mismo importador.
extension AppStore {
    /// Si la otra no responde en este tiempo, aparece «Seguir igual».
    static let followPatience: TimeInterval = 30
    /// Un paquete que nadie instaló se borra a los 7 días.
    static let transferLifetime: TimeInterval = 7 * 86_400
    /// Lo que pediste vale un día: lo que llegue después se instala solo si lo volvés a pedir.
    static let requestLifetime: TimeInterval = 86_400

    // MARK: - Lo que tocás

    /// «Seguir acá»: le pide la sesión a la computadora donde vive.
    public func followHere(_ id: UUID) {
        guard let sync = accountSync, sessionContext(id)?.session.elsewhere != nil else { return }
        sync.failedInstalls.remove(id)
        following[id] = .asking(since: environment.now())
        sync.wanted[id] = .request
        noteRequest(id, sync)
        syncSoon()
    }

    /// «Seguir igual»: la otra no responde; sigue acá con lo último que se guardó en la cuenta.
    public func followAnyway(_ id: UUID) {
        guard let sync = accountSync, sessionContext(id)?.session.elsewhere != nil else { return }
        sync.failedInstalls.remove(id)
        following[id] = .installing
        sync.wanted[id] = .force
        noteRequest(id, sync)
        syncSoon()
    }

    public func cancelFollow(_ id: UUID) {
        guard let sync = accountSync else { return }
        following[id] = nil
        sync.wanted[id] = .cancel
        sync.state.requested?[Self.ref(id)] = nil
        syncSoon()
    }

    /// «Reintentar»: si la sesión ya es de acá, vuelve a instalarla; si no, la vuelve a pedir.
    public func retryFollow(_ id: UUID) {
        guard let sync = accountSync else { return }
        sync.failedInstalls.remove(id)
        if sync.state.leases?[Self.ref(id)]?.holder == sync.device {
            following[id] = .installing
            noteRequest(id, sync)
            syncSoon()
        } else {
            followHere(id)
        }
    }

    /// Anota que la pediste acá: es lo que permite instalarla cuando llegue.
    private func noteRequest(_ id: UUID, _ sync: AccountSync) {
        sync.state.requested = (sync.state.requested ?? [:]).merging([Self.ref(id): environment.now()]) { $1 }
    }

    /// La sesión ya es de acá pero su paquete no se pudo usar: se puede «Seguir igual» con lo que haya en la cuenta.
    public func followCanSkipPackage(_ id: UUID) -> Bool {
        guard case .failed? = following[id], let sync = accountSync, let lease = sync.state.leases?[Self.ref(id)] else { return false }
        return lease.holder == sync.device && lease.transfer != nil
    }

    /// Ya pasó el tiempo de esperar a la otra: se puede «Seguir igual».
    public func followIsQuiet(_ id: UUID) -> Bool {
        guard case .asking(let since)? = following[id] else { return false }
        return environment.now().timeIntervalSince(since) >= Self.followPatience
    }

    // MARK: - En cada pasada

    func syncLeases(_ sync: AccountSync) async throws {
        let now = environment.now()
        var changed: [String: SessionLease] = [:]
        for entry in await sync.objects.known(.lease) where entry.have != entry.seen {
            guard let data = try await fetchWhole(.lease, entry.ref, sync), let lease = SessionLease.decode(data) else { continue }
            sync.state.leases = (sync.state.leases ?? [:]).merging([entry.ref: lease]) { $1 }
            changed[entry.ref] = lease
        }
        for (ref, lease) in changed {
            guard let id = UUID(uuidString: ref), let session = sessionContext(id)?.session else { continue }
            // Pasó de una computadora a otra, ninguna esta: se ve dónde está ahora.
            if lease.holder != sync.device, let elsewhere = session.elsewhere, elsewhere != lease.holder {
                projects.updateSession(id) { $0.elsewhere = lease.holder }
                scheduleSave()
            }
            // La otra no pudo mandarla.
            if case .asking? = following[id], lease.request == nil, let error = lease.error {
                following[id] = .failed(String(localized: "«\(account.deviceName(for: lease.holder))» no pudo mandarla: \(error)"))
            }
        }
        try await sendFollowRequests(sync, now: now)
        try await answerFollowRequests(sync, now: now)
        // Otra se la llevó (con «Seguir igual», o pasó por otra mientras esta estaba apagada).
        for (ref, lease) in changed where lease.holder != sync.device && lease.request == nil && lease.error == nil {
            if let id = UUID(uuidString: ref), sync.localSessions.contains(id) { await yieldSession(id, to: lease.holder, sync) }
        }
        await installArrivedSessions(sync)
        await stopSessionsLivingElsewhere()
        for (ref, date) in sync.state.requested ?? [:] where now.timeIntervalSince(date) > Self.requestLifetime {
            sync.state.requested?[ref] = nil
        }
        for (transfer, date) in sync.state.transfers ?? [:] where now.timeIntervalSince(date) > Self.transferLifetime {
            try? await sync.objects.destroy(.transfer, transfer)
            sync.state.transfers?[transfer] = nil
        }
    }

    /// Escribe en la cuenta lo que pediste acá.
    func sendFollowRequests(_ sync: AccountSync, now: Date) async throws {
        for (id, action) in sync.wanted {
            let ref = Self.ref(id)
            let current = sync.state.leases?[ref]
            guard let session = sessionContext(id)?.session else {
                sync.wanted[id] = nil
                following[id] = nil
                continue
            }
            switch action {
            case .cancel:
                if var lease = current, lease.request == sync.device, lease.holder != sync.device {
                    lease.request = nil
                    lease.requestedAt = nil
                    guard try await writeLease(lease, ref, sync) else { continue }
                }
            case .request, .force:
                // Ya está acá, o ya es de acá y falta instalarla (lo hace `installArrivedSessions`).
                guard let holder = session.elsewhere, current?.holder != sync.device else {
                    if session.elsewhere == nil { following[id] = nil }
                    // «Seguir igual» con el paquete perdido: se sigue con lo que haya en la cuenta.
                    if action == .force, session.elsewhere != nil, let lost = current, lost.transfer != nil {
                        guard try await writeLease(SessionLease(holder: sync.device, previous: lost.previous, forced: true), ref, sync) else { continue }
                    }
                    break
                }
                if let other = current?.pendingRequest(now: now), other != sync.device {
                    following[id] = .failed(String(localized: "La está pidiendo «\(account.deviceName(for: other))». Probá de nuevo en un rato."))
                    break
                }
                let lease = action == .request
                    ? SessionLease(holder: current?.holder ?? holder, request: sync.device,
                                   requestedAt: Int64(now.timeIntervalSince1970 * 1000))
                    : SessionLease(holder: sync.device, previous: current?.holder ?? holder, forced: true)
                guard try await writeLease(lease, ref, sync) else { continue }
            }
            sync.wanted[id] = nil
        }
    }

    /// Otra computadora pidió una sesión que vive acá: se corta, se sube el paquete y se le pasa.
    func answerFollowRequests(_ sync: AccountSync, now: Date) async throws {
        for (ref, lease) in sync.state.leases ?? [:] {
            guard let requester = lease.pendingRequest(now: now), requester != sync.device, let id = UUID(uuidString: ref),
                  let ctx = sessionContext(id), ctx.session.elsewhere == nil else { continue }
            // Solo a una que sigue en la cuenta. Una recién sumada puede faltar en la lista: se vuelve a pedir.
            if !isInAccount(requester) { await account.refresh() }
            guard isInAccount(requester) else { continue }
            try await handOff(ctx, to: requester, lease: lease, sync)
        }
    }

    private func isInAccount(_ device: String) -> Bool {
        account.devices.contains { $0.approved && Self.ref($0.id) == device }
    }

    func handOff(_ ctx: (project: Project, branch: Branch, session: Session), to requester: String, lease: SessionLease, _ sync: AccountSync) async throws {
        let id = ctx.session.id
        let ref = Self.ref(id)
        sendingAway.insert(id)
        defer { sendingAway.remove(id) }
        await stopForHandoff([id])
        guard let current = sessionContext(id) else { return }
        let source = HandoffExporter.Source(project: current.project, branch: current.branch, session: current.session)
        let exporter = HandoffExporter(agents: environment.agents, historyDir: environment.paths.historyDir, workDir: handoffWorkDir,
                                       carriesDrafts: true)
        let machine = environment.handoff.machine
        let outgoing = environment.paths.syncDir.appendingPathComponent("outgoing", isDirectory: true)
        let now = environment.now()
        let packed = await Task.detached(priority: .userInitiated) { () -> Result<(UUID, String?, Data, String), Error> in
            Result {
                let result = try exporter.export([source], machine: machine, to: outgoing, now: now)
                guard let package = result.package else {
                    throw HandoffError(result.failures.first?.message ?? String(localized: "No pude guardar la sesión."))
                }
                defer { try? FileManager.default.removeItem(at: package.url) }
                let (content, list) = try TransferPackage.pack(package.url)
                return (package.id, package.manifest.items.first?.code?.tree, content, list)
            }
        }.value
        do {
            let (packageId, tree, content, list) = try packed.get()
            let transfer = Self.ref(packageId)
            try await freeingSpace(sync) {
                try await sync.objects.replace(.transfer, transfer, content: content, meta: ["session": ref, "files": list])
            }
            guard try await writeLease(SessionLease(holder: requester, transfer: transfer, previous: sync.device), ref, sync) else {
                // La que la pidió cambió de idea, o se la llevó igual, mientras tanto.
                try? await sync.objects.destroy(.transfer, transfer)
                return
            }
            sync.state.transfers = (sync.state.transfers ?? [:]).merging([transfer: now]) { $1 }
            sync.state.sentTrees = (sync.state.sentTrees ?? [:]).merging([ref: tree ?? ""]) { $1 }
            projects.updateSession(id) {
                $0.elsewhere = requester
                $0.keepPromptAsDraft()
            }
            saveNow()
        } catch AccountAPIError.offline {
            // Sin conexión: el pedido sigue ahí y se responde en la próxima pasada.
            throw AccountAPIError.offline
        } catch {
            let message = (error as? AccountAPIError)?.message ?? error.localizedDescription
            _ = try await writeLease(SessionLease(holder: sync.device, previous: lease.previous, error: message), ref, sync)
        }
    }

    /// «Seguir igual» desde otra computadora mientras esta estaba apagada: la sesión deja de abrirse acá y
    /// lo que había sin commitear queda en un stash (si ninguna otra sesión de acá usa esa carpeta).
    func yieldSession(_ id: UUID, to holder: String, _ sync: AccountSync) async {
        guard let ctx = sessionContext(id) else { return }
        await stopForHandoff([id])
        projects.updateSession(id) {
            $0.elsewhere = holder
            $0.keepPromptAsDraft()
        }
        saveNow()
        let name = account.deviceName(for: holder)
        let directory = ctx.project.directory(for: ctx.branch)
        let shared = ctx.project.branches.contains { branch in
            samePath(ctx.project.directory(for: branch), directory)
                && branch.sessions.contains { $0.id != id && $0.elsewhere == nil && !$0.isArchived }
        } || busyDirectories().contains { samePath($0, directory) }
        var body = String(localized: "Acá ya no se abre.")
        if !ctx.project.isScratch, !shared {
            let message = String(localized: "Havebee: lo que había acá cuando «\(ctx.session.name)» siguió en «\(name)»")
            let git = handoffImporter.git
            let stashed = await Task.detached(priority: .userInitiated) { () -> Bool in
                let status = git.run(["status", "--porcelain"], in: directory)
                guard status.ok, !status.output.isEmpty else { return false }
                return git.run(["stash", "push", "--include-untracked", "--quiet", "-m", message], in: directory).ok
            }.value
            if stashed { body = String(localized: "Lo que tenías sin commitear en \(shortPath(directory)) quedó en un stash: «\(message)».") }
        }
        environment.notifier.post(sessionId: id, title: String(localized: "«\(ctx.session.name)» sigue en «\(name)»"), subtitle: ctx.project.name,
                                  body: body, kind: .info)
    }

    /// Las sesiones que pediste y ahora son de acá: con el paquete que mandó la otra, o («Seguir igual») con
    /// la conversación que quedó en la cuenta. Una que no pediste no se instala (`requested`).
    func installArrivedSessions(_ sync: AccountSync) async {
        for (ref, lease) in sync.state.leases ?? [:] where lease.holder == sync.device {
            guard let id = UUID(uuidString: ref), let previous = sessionContext(id)?.session.elsewhere,
                  sync.state.requested?[ref] != nil, !sync.failedInstalls.contains(id) else { continue }
            following[id] = .installing
            let result: Result<HandoffImporter.Imported, Error>
            if let transfer = lease.transfer {
                if let entry = await sync.objects.entry(.transfer, transfer), !entry.destroyed {
                    result = await installTransfer(id, transfer, sync)
                } else {
                    // Sin el paquete, lo que hay en la cuenta es más viejo: se avisa, y decidís vos.
                    result = .failure(HandoffError(String(localized: "Lo que mandó la otra computadora ya no está en la cuenta. Con «Seguir igual» sigue acá con la última conversación que se guardó, sin lo que tenía sin commitear.")))
                }
            } else {
                result = await installFromAccount(id, from: previous, sync)
            }
            switch result {
            case .success(let imported):
                if let transfer = lease.transfer {
                    try? await sync.objects.destroy(.transfer, transfer)
                    _ = try? await writeLease(SessionLease(holder: sync.device, previous: lease.previous), ref, sync)
                }
                sync.state.sentTrees?[ref] = nil
                sync.state.requested?[ref] = nil
                following[id] = nil
                saveNow()
                if let session = sessionContext(id)?.session, !imported.notes.isEmpty {
                    environment.notifier.post(sessionId: id, title: String(localized: "Seguís acá con «\(session.name)»"), subtitle: "",
                                              body: imported.notes.joined(separator: "\n"), kind: .info)
                }
                if selection == .session(id) { activate(id) }
            case .failure(let error):
                sync.failedInstalls.insert(id)
                following[id] = .failed(error.localizedDescription)
            }
        }
    }

    func installTransfer(_ id: UUID, _ transfer: String, _ sync: AccountSync) async -> Result<HandoffImporter.Imported, Error> {
        // El nombre del paquete va a una carpeta: solo un UUID, como lo arma `handOff`.
        guard let package = UUID(uuidString: transfer), Self.ref(package) == transfer else {
            return .failure(HandoffError(String(localized: "El paquete con la sesión no es válido.")))
        }
        let root = environment.paths.syncDir.appendingPathComponent("incoming", isDirectory: true)
        let folder = root.appendingPathComponent(transfer, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            guard let list = await sync.objects.entry(.transfer, transfer)?.seen?.meta["files"],
                  let content = try await fetchWhole(.transfer, transfer, sync) else {
                throw HandoffError(String(localized: "El paquete con la sesión todavía no llegó. Probá de nuevo en un rato."))
            }
            let package = try await Task.detached(priority: .userInitiated) { () throws -> HandoffPackage? in
                try? FileManager.default.removeItem(at: folder)
                try TransferPackage.unpack(content, list: list, into: folder)
                return Handoff.packages(in: root).first { $0.url.lastPathComponent == transfer }
            }.value
            guard let package, let item = package.manifest.items.first(where: { $0.id == id }) else {
                throw HandoffError(String(localized: "El paquete no trae esta sesión."))
            }
            return await installItemHere(item, folder: folder, machine: package.manifest.machine, sync)
        } catch {
            return .failure(error)
        }
    }

    /// «Seguir igual»: arma el paquete acá, con la conversación de la cuenta y la rama como esté acá o en
    /// el remoto.
    func installFromAccount(_ id: UUID, from previous: String, _ sync: AccountSync) async -> Result<HandoffImporter.Imported, Error> {
        guard let ctx = sessionContext(id) else { return .failure(HandoffError(String(localized: "La sesión ya no está."))) }
        let ref = Self.ref(id)
        let folder = environment.paths.syncDir.appendingPathComponent("incoming/\(UUID().uuidString)", isDirectory: true)
        let sessionFolder = folder.appendingPathComponent(id.uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            var directory = ctx.project.directory(for: ctx.branch)
            var files: [HandoffFile] = []
            for entry in await sync.objects.known(.conversation) where entry.seen?.meta["session"] == ref {
                let parts = entry.ref.split(separator: "/", maxSplits: 1).map(String.init)
                guard parts.count == 2, let place = HandoffFile.Place(rawValue: parts[0]), place != .history,
                      Handoff.isSafeRelativePath(parts[1]),
                      let data = try await fetchWhole(.conversation, entry.ref, sync) else { continue }
                if let source = entry.seen?.meta["directory"] { directory = source }
                let path = parts[1]
                files.append(try await Task.detached(priority: .userInitiated) { () throws -> HandoffFile in
                    let raw = folder.appendingPathComponent("raw-\(UUID().uuidString)")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try data.write(to: raw)
                    defer { try? FileManager.default.removeItem(at: raw) }
                    return try HandoffExporter.packFile(raw, place: place, path: path, into: sessionFolder)
                }.value)
            }
            let importer = handoffImporter
            let project = ctx.project
            let branch = ctx.branch
            let code: HandoffCode? = project.isScratch ? nil : try await Task.detached(priority: .userInitiated) {
                try importer.codeFromRepository(branch: branch.name, repo: project.path)
            }.value
            var session = ctx.session
            session.elsewhere = nil
            // Con qué permisos estaba allá solo lo dice el paquete, que acá no hay: pudo ser «Preguntar antes de cada
            // cambio», así que arranca preguntando aunque acá tuviera otros.
            session.start = session.kind.takesPrompt ? SessionStart(permissions: .asking(for: session.kind)) : nil
            let item = HandoffItem(
                project: HandoffProject(id: project.id, name: project.name, path: project.path, remotes: [], isScratch: project.isScratch,
                                        color: project.color, icon: nil, commands: project.commands),
                branch: HandoffBranch(id: branch.id, name: branch.name, mode: branch.mode, worktreePath: branch.worktreePath,
                                      color: branch.color),
                session: session, directory: directory, code: code, files: files)
            let machine = HandoffMachine(id: UUID(uuidString: previous) ?? UUID(), name: account.deviceName(for: previous),
                                         home: environment.home.path)
            return await installItemHere(item, folder: folder, machine: machine, sync)
        } catch {
            return .failure(error)
        }
    }

    func installItemHere(_ item: HandoffItem, folder: URL, machine: HandoffMachine,
                         _ sync: AccountSync) async -> Result<HandoffImporter.Imported, Error> {
        let importer = handoffImporter
        let snapshot = projects
        let known = await Task.detached(priority: .userInitiated) { importer.knownProjects(snapshot) }.value
        let worktree = await handoffWorktreeOptions()
        let backups = accountInstallBackupsDir
        let result = await installHandoffItem(item, from: folder, machine: machine, known: known, worktree: worktree,
                                              sentTree: sync.state.sentTrees?[Self.ref(item.id)].flatMap { $0.isEmpty ? nil : $0 },
                                              backups: backups, report: { _ in })
        let purge = { () -> HandoffImporter in
            var purge = importer
            purge.backupsDir = backups
            return purge
        }()
        await Task.detached(priority: .utility) { purge.purgeBackups() }.value
        return result.map(\.0)
    }

    /// Una sesión que vive en otra computadora no corre acá (por ejemplo, si lo dijo un proyecto que llegó).
    func stopSessionsLivingElsewhere() async {
        let ids = projects.flatMap(\.allSessions).filter { session in
            guard session.elsewhere != nil, let rt = runtimes[session.id] else { return false }
            return rt.isRunning || rt.isLaunching
        }.map(\.id)
        if !ids.isEmpty { await stopForHandoff(ids) }
    }

    // MARK: - Por dentro

    /// Escribe el lease con la versión que se tenía. Si otra lo cambió mientras tanto, no escribe: la
    /// próxima pasada lo lee y lo vuelve a ver.
    func writeLease(_ lease: SessionLease, _ ref: String, _ sync: AccountSync) async throws -> Bool {
        do {
            try await sync.objects.replace(.lease, ref, content: lease.encoded(), meta: ["session": ref])
        } catch AccountAPIError.conflict {
            sync.again = true
            return false
        }
        sync.state.leases = (sync.state.leases ?? [:]).merging([ref: lease]) { $1 }
        return true
    }

    /// El contenido entero de un objeto, aunque ya se haya bajado.
    func fetchWhole(_ kind: SyncKind, _ ref: String, _ sync: AccountSync) async throws -> Data? {
        await sync.objects.forgetContent(kind, ref)
        let fetched = FetchedData()
        do {
            try await sync.objects.fetch(kind, ref) { content in
                if case .whole(let data) = content { fetched.value = data }
            }
        } catch SyncError.stale {
            sync.again = true
            return nil
        } catch is SyncError {
            return nil
        }
        return fetched.value
    }
}
