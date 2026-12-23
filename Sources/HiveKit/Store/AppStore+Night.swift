import Foundation
import HiveCore

/// El trabajo de noche: mira cómo va cada encargo y cumple lo que deciden las reglas (ver `NightShift`).
extension AppStore {
    /// El aviso del final no es de una sesión: tocarlo abre el Inicio.
    static let nightNotificationId = UUID(uuidString: "A0C0C0A0-0000-4000-8000-000000000003")!
    /// Cada cuántos segundos se guarda lo que lleva trabajado el que está en curso.
    static let nightSaveInterval = 60

    // MARK: - Lo que hacés vos

    func addErrand(_ errand: Errand) {
        night.errands.append(errand)
        saveNight()
    }

    /// Cambia uno que todavía no empezó.
    func updateErrand(_ errand: Errand) {
        guard let index = night.errands.firstIndex(where: { $0.id == errand.id && $0.phase == .waiting }) else { return }
        night.errands[index] = errand
        saveNight()
    }

    /// Saca de la lista uno que no está en curso. Su rama y su sesión quedan.
    func removeErrand(_ id: UUID) {
        guard let index = night.errands.firstIndex(where: { $0.id == id && !$0.isBusy }) else { return }
        night.errands.remove(at: index)
        saveNight()
    }

    /// Mueve uno que no empezó al lugar de otro.
    func moveErrand(_ id: UUID, to target: UUID) {
        guard id != target, let from = night.errands.firstIndex(where: { $0.id == id && $0.phase == .waiting }),
              let to = night.errands.firstIndex(where: { $0.id == target && $0.phase == .waiting }) else { return }
        night.errands.insert(night.errands.remove(at: from), at: to)
        saveNight()
    }

    /// Arrastrar en la lista: los que ya empezaron no se mueven.
    func moveErrands(from source: IndexSet, to destination: Int) {
        guard source.allSatisfy({ night.errands[$0].phase == .waiting }) else { return }
        var errands = night.errands
        let moved = source.map { errands[$0] }
        for index in source.reversed() { errands.remove(at: index) }
        errands.insert(contentsOf: moved, at: destination - source.count(in: 0..<destination))
        night.errands = errands
        saveNight()
    }

    func clearFinishedErrands() {
        night.clearFinished()
        saveNight()
    }

    /// Una para completar: en el proyecto abierto, con la IA de la última.
    func newErrand() -> Errand? {
        guard let project = currentProjectId.flatMap(project).flatMap({ $0.isScratch ? nil : $0 }) ?? repoProjects.first else { return nil }
        let availability = AgentAvailability.shared(for: self)
        let kind = night.errands.last?.kind ?? NightShift.agents.first { availability.isInstalled($0) } ?? .claude
        return Errand(projectId: project.id, kind: kind, start: SessionStart(permissions: .auto))
    }

    func beginNight() {
        night.begin(now: environment.now())
        saveNight()
        tickNight(now: environment.now())
    }

    func pauseNight() {
        night.pause(now: environment.now())
        saveNight()
        keepAwake()
    }

    // MARK: - Guardar

    /// Va aparte del resto del estado: es de esta computadora y no viaja con la cuenta.
    func loadNight() {
        guard let data = try? Data(contentsOf: environment.paths.nightFile),
              let saved = try? JSONDecoder().decode(NightShift.self, from: data) else { return }
        night = saved
        // Con la rama en el estado guardado, quedó creada entera. Si no, se empieza de nuevo con otra.
        night.recover { errand in nightBranch(of: errand) != nil }
    }

    func saveNight() {
        guard !persistenceBlocked else { return }
        do {
            try FileManager.default.createDirectory(at: environment.paths.root, withIntermediateDirectories: true)
            try JSONEncoder().encode(night).write(to: environment.paths.nightFile, options: .atomic)
        } catch {
            alert = AppAlert(title: String(localized: "No pude guardar el trabajo de noche"), message: error.localizedDescription)
        }
    }

    // MARK: - Un paso

    /// Uno por segundo, mientras la Mac esté despierta.
    func tickNight(now: Date) {
        guard night.isOn || night.errands.contains(where: { $0.phase != .waiting && !$0.isOver }) else { return }
        let phases = night.errands.map(\.phase), wasOn = night.isOn
        var sights: [UUID: ErrandSight] = [:]
        for errand in night.errands { sights[errand.id] = sight(of: errand, now: now) }
        let orders = night.step(.init(now: now, isPlugged: environment.isPluggedIn(), sights: sights, budgets: night.isOn ? nightBudgets(now: now) : [:]))
        nightTicks += 1
        // Primero queda anotado: si Havebee se cae en el medio, no se repite ninguno.
        if phases != night.errands.map(\.phase) || wasOn != night.isOn || nightTicks.isMultiple(of: Self.nightSaveInterval) { saveNight() }
        for order in orders { carryOut(order) }
        for (errand, before) in zip(night.errands, phases) where errand.phase != before && (errand.isOver || errand.needsYou) { countChanges(of: errand) }
        keepAwake()
    }

    private func carryOut(_ order: NightShift.Order) {
        switch order {
        case .prepare(let id): prepareErrand(id)
        case .launch(let id): launchErrand(id)
        case .reopen(let id): reopenErrand(id)
        case .nudge(let id):
            guard let session = errand(id)?.sessionId else { return }
            reply(String(localized: "Seguí con lo que estabas haciendo.", comment: "Se le escribe al agente"), to: [session])
        case .interrupt(let id):
            guard let session = errand(id)?.sessionId else { return }
            runtimes[session]?.terminal?.sendInput([0x1B])
        case .stop(let id):
            guard let session = errand(id)?.sessionId else { return }
            stop(session)
        case .ended: announceNightEnd()
        }
    }

    /// Frenaste o terminó: cuánto cambió hasta ahí.
    private func countChanges(of errand: Errand) {
        guard let base = errand.baseCommit, let folder = nightBranch(of: errand)?.worktreePath else { return }
        let git = self.git
        Task {
            guard let count = await Task.detached(priority: .utility, operation: { git.changes(since: base, in: folder)?.count }).value else { return }
            night.counted(errand.id, count)
            saveNight()
        }
    }

    /// Abre todo lo que cambió un encargo, también lo que ya dejó en commits.
    func showChanges(of errand: Errand) {
        guard let base = errand.baseCommit, let folder = nightBranch(of: errand)?.worktreePath else { return }
        let git = self.git
        Task {
            guard let changes = await Task.detached(priority: .userInitiated, operation: { git.changes(since: base, in: folder) }).value else {
                alert = AppAlert(title: String(localized: "No pude leer los cambios"), message: String(localized: "git no contestó en «\(folder)»."))
                return
            }
            showsNight = false
            if changes.changes.isEmpty { showNotice(String(localized: "No cambió ningún archivo")) } else { diffTarget = .make(directory: folder, changes: changes) }
        }
    }

    /// Cierra la lista y va a la sesión de un encargo.
    func openErrand(_ errand: Errand) {
        guard let id = errand.sessionId, sessionContext(id) != nil else { return }
        showsNight = false
        HiveNavigator.reveal(self, session: id)
    }

    private func errand(_ id: UUID) -> Errand? { night.errands.first { $0.id == id } }

    /// Lo que no se puede saber mirando su sesión: por qué no se pudo empezar, o que ya no tenía nada pendiente.
    private func report(_ sight: ErrandSight, of id: UUID) { nightReports[id] = sight }

    private func prepareErrand(_ id: UUID) {
        guard let errand = errand(id) else { return }
        guard let project = project(errand.projectId) else { return report(.broken(String(localized: "El proyecto ya no está en Havebee")), of: id) }
        let git = self.git, home = environment.home, head = mainHead(of: project.id)
        let ownDatabase = environment.defaults.object(forKey: "worktreeOwnDatabase") as? Bool ?? true
        nightReports[id] = nil
        Task {
            let request = await Task.detached(priority: .userInitiated) {
                _ = git.fetch(project.path, timeout: 10)
                return AutomaticBranch.request(for: errand.title, project: project, base: errand.base, head: head, home: home,
                                               ownDatabase: ownDatabase, git: git)
            }.value
            night.named(id, branch: request.name)
            saveNight()
            if let failure = await createBranch(request, quietly: true) { report(.broken(failure), of: id) }
        }
    }

    private func launchErrand(_ id: UUID) {
        guard let errand = errand(id), let branch = nightBranch(of: errand),
              let session = addSession(to: branch.id, kind: errand.kind, start: errand.start.cleaned) else {
            return report(.broken(String(localized: "No pude abrir su sesión")), of: id)
        }
        saveNow()
        night.opened(id, session: session.id, baseCommit: branch.worktreePath.flatMap { git.revision("HEAD", in: $0) })
        saveNight()
        launch(session.id) { [weak self] result in
            switch result {
            case .started: break
            case .missingAgent: self?.report(.broken(String(localized: "No encontré \(errand.kind.label) en esta computadora")), of: id)
            case .missingFolder, .missingConversation, .nothingPending: self?.report(.broken(String(localized: "No encuentro la carpeta de la rama")), of: id)
            }
        }
    }

    /// Se cerró sola, o se cerró Havebee: sigue la misma conversación. El pedido no se manda de nuevo.
    private func reopenErrand(_ id: UUID) {
        guard let session = errand(id)?.sessionId else { return }
        launch(session, onlyToResume: true) { [weak self] result in
            guard let self else { return }
            switch result {
            case .started: break
            case .nothingPending: report(.finished(question: question(from: session)), of: id)
            case .missingConversation: report(.broken(String(localized: "Se cerró a medias y no encuentro su conversación")), of: id)
            case .missingAgent, .missingFolder: report(.broken(String(localized: "Se cerró a medias y no se pudo volver a abrir")), of: id)
            }
        }
    }

    // MARK: - Lo que se ve

    func nightBranch(of errand: Errand) -> Branch? {
        project(errand.projectId)?.branches.first { $0.name == errand.branchName && $0.mode == .worktree }
    }

    private func sight(of errand: Errand, now: Date) -> ErrandSight? {
        guard errand.phase != .waiting, !errand.isOver else { return nil }
        if let report = nightReports.removeValue(forKey: errand.id) { return report }
        guard let id = errand.sessionId else { return branchSight(of: errand) }
        guard let ctx = sessionContext(id), !ctx.session.isArchived, let rt = runtimes[id] else { return .gone }
        guard !rt.isLaunching, !rt.isSwitchingAgent, !awaitingGuardian.contains(id), !resuming.contains(id) else { return nil }
        switch rt.status {
        case .idle, .stopping: return nil
        case .working: return .working
        case .attention: return .permission(rt.notice)
        case .paused: return .paused(until: rt.pause?.releasesAt)
        case .failed:
            // Codex no tiene pausa: se corta, y no sigue solo cuando se libera.
            if let until = nightBudget(rt.kind, now: now).blockedUntil { return .paused(until: until == .distantFuture ? nil : until) }
            return errand.phase == .paused ? .released : .failed(rt.notice ?? rt.status.label(for: rt.kind), passing: rt.mayPass)
        case .waiting:
            if errand.phase == .paused { return .released }
            if errand.needsYou { return nil }
            if ctx.session.start?.promptSent == true { return .stalled(rt.notice ?? Self.startStalledNotice) }
            return .finished(question: question(from: id))
        case .crashed, .dormant: return .closed
        case .exited: return errand.needsYou ? nil : .broken(String(localized: "Se cerró a medias"))
        }
    }

    private func branchSight(of errand: Errand) -> ErrandSight? {
        guard let branch = nightBranch(of: errand) else { return nil }
        guard branch.setupCommand != nil else { return .ready }
        guard let run = preparationRuns[branch.id].flatMap({ id in commandRuns.first { $0.id == id } }) else {
            // Havebee se cerró mientras se preparaba.
            if gitOperations == 0 { retryPreparation(branch.id, quietly: true) }
            return nil
        }
        return run.running || run.exitCode == 0 ? nil : .broken(String(localized: "No terminó la preparación de su rama"))
    }

    /// Lo que te preguntó al terminar, si preguntó algo.
    func question(from id: UUID) -> String? {
        history.load(id).last { $0.role == .assistant }.flatMap { AnswerQuestion.last(in: $0.text) }
    }

    private func nightBudget(_ kind: SessionKind, now: Date) -> NightShift.Budget { .init(lastUsage[kind], now: now) }

    /// Las IAs instaladas que ya usaste o elegiste: con otra podría faltar iniciar sesión.
    private func nightBudgets(now: Date) -> [SessionKind: NightShift.Budget] {
        let chosen = Set(night.errands.map(\.kind)), used = Set(projects.flatMap(\.allSessions).filter { $0.agentSessionId != nil }.map(\.kind))
        var budgets: [SessionKind: NightShift.Budget] = [:]
        for kind in NightShift.agents where chosen.contains(kind) || used.contains(kind) {
            guard let binary = kind.binary, environment.processes.resolve(binary, path: currentPATH) != nil else { continue }
            budgets[kind] = nightBudget(kind, now: now)
        }
        return budgets
    }

    /// Mientras el trabajo de noche siga con ella, no avisa por su cuenta: hay un solo aviso, al final.
    func isQuietAtNight(_ session: UUID) -> Bool {
        night.errands.contains { $0.sessionId == session && (night.isOn || $0.isBusy) }
    }

    func isQuietAtNight(branch: Branch) -> Bool {
        night.errands.contains { $0.isBusy && $0.sessionId == nil && $0.branchName == branch.name }
    }

    private func keepAwake() {
        environment.keepAwake((night.isOn || night.isWorking) && environment.isPluggedIn())
    }

    private func announceNightEnd() {
        environment.notifier.post(sessionId: Self.nightNotificationId, title: String(localized: "Terminó el trabajo de noche"), subtitle: "",
                                  body: NightSummary(night).text, kind: .info)
    }
}

/// Cómo terminó la noche, en una línea.
struct NightSummary {
    let done: Int, needYou: Int, failed: Int, working: Int, paused: Int, waiting: Int

    init(_ night: NightShift) {
        done = night.errands.count { $0.phase == .done }
        needYou = night.errands.count(where: \.needsYou)
        failed = night.errands.count { $0.phase == .failed || $0.phase == .tooLong }
        working = night.errands.count(where: \.isBusy)
        paused = night.errands.count { $0.phase == .paused }
        waiting = night.waiting.count
    }

    var text: String {
        var parts: [String] = []
        if done > 0 { parts.append(done == 1 ? String(localized: "1 hecha") : String(localized: "\(done) hechas")) }
        if needYou > 0 { parts.append(needYou == 1 ? String(localized: "1 te espera") : String(localized: "\(needYou) te esperan")) }
        if failed > 0 { parts.append(failed == 1 ? String(localized: "1 no terminó") : String(localized: "\(failed) no terminaron")) }
        if working > 0 { parts.append(working == 1 ? String(localized: "1 trabajando") : String(localized: "\(working) trabajando")) }
        if paused > 0 { parts.append(String(localized: "\(paused) en pausa")) }
        if waiting > 0 { parts.append(waiting == 1 ? String(localized: "1 sin empezar") : String(localized: "\(waiting) sin empezar")) }
        return parts.joined(separator: " · ")
    }
}
