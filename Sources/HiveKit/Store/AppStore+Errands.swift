import Foundation
import HiveCore

/// Lo que tienen en común el trabajo de noche y las carreras: cada encargo tiene su rama, su copia y su sesión.
extension AppStore {
    /// Cada cuántos segundos se guarda lo que lleva trabajado el que está en curso.
    static let errandSaveInterval = 60

    private var allErrands: [Errand] { night.errands + races.flatMap(\.entries) }

    private func errand(_ id: UUID) -> Errand? { allErrands.first { $0.id == id } }

    private func changeErrand(_ id: UUID, _ body: (inout Errand) -> Void) {
        if night.errands.contains(where: { $0.id == id }) {
            night.change(id, body)
            saveNight()
        } else if let race = races.firstIndex(where: { $0.entries.contains { $0.id == id } }) {
            races[race].change(id, body)
            saveRaces()
        }
    }

    // MARK: - Guardar

    /// Va aparte del resto del estado: es de esta computadora y no viaja con la cuenta.
    func saveErrands(_ value: some Encodable, to file: URL, failure: String) {
        guard !persistenceBlocked else { return }
        do {
            try FileManager.default.createDirectory(at: environment.paths.root, withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: file, options: .atomic)
        } catch {
            alert = AppAlert(title: failure, message: error.localizedDescription)
        }
    }

    // MARK: - Cumplir las órdenes

    func carryOut(_ order: ErrandOrder) {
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
        // Son de cada lista.
        case .check, .ended: break
        }
    }

    /// Lo que no se puede saber mirando su sesión: por qué no se pudo empezar, o que ya no tenía nada pendiente.
    private func report(_ sight: ErrandSight, of id: UUID) { errandReports[id] = sight }

    private func prepareErrand(_ id: UUID) {
        guard let errand = errand(id) else { return }
        guard let project = project(errand.projectId) else { return report(.broken(String(localized: "El proyecto ya no está en Havebee")), of: id) }
        let git = self.git, home = environment.home, head = mainHead(of: project.id)
        let ownDatabase = environment.defaults.object(forKey: "worktreeOwnDatabase") as? Bool ?? true
        // En una carrera ya se sabe de qué commit sale, y el nombre dice de quién es cada rama.
        let isRacing = races.contains { $0.entries.contains { $0.id == id } }
        let suffix = isRacing ? "-\(errand.kind.rawValue)" : ""
        errandReports[id] = nil
        Task {
            let request = await Task.detached(priority: .userInitiated) {
                if !isRacing { _ = git.fetch(project.path, timeout: 10) }
                return AutomaticBranch.request(for: errand.title, suffix: suffix, project: project, base: errand.base, head: head, home: home,
                                               ownDatabase: ownDatabase, git: git)
            }.value
            changeErrand(id) { $0.named(request.name) }
            if let failure = await createBranch(request, quietly: true) { report(.broken(failure), of: id) }
        }
    }

    private func launchErrand(_ id: UUID) {
        guard let errand = errand(id), let branch = errandBranch(errand),
              let session = addSession(to: branch.id, kind: errand.kind, start: errand.start.cleaned) else {
            return report(.broken(String(localized: "No pude abrir su sesión")), of: id)
        }
        saveNow()
        let base = races.first { $0.entries.contains { $0.id == id } }?.baseCommit ?? branch.worktreePath.flatMap { git.revision("HEAD", in: $0) }
        changeErrand(id) { $0.opened(session: session.id, baseCommit: base) }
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

    func errandBranch(_ errand: Errand) -> Branch? {
        project(errand.projectId)?.branches.first { $0.name == errand.branchName && $0.mode == .worktree }
    }

    func sight(of errand: Errand, now: Date) -> ErrandSight? {
        guard errand.phase != .waiting else { return nil }
        if let report = errandReports.removeValue(forKey: errand.id) { return report }
        guard let id = errand.sessionId else { return branchSight(of: errand) }
        guard let ctx = sessionContext(id), !ctx.session.isArchived, let rt = runtimes[id] else { return .gone }
        guard !rt.isLaunching, !rt.isSwitchingAgent, !awaitingGuardian.contains(id), !resuming.contains(id) else { return nil }
        switch rt.status {
        case .idle, .stopping: return nil
        case .working: return rt.isStopping ? nil : .working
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
            // Termina cuando terminan de revisarla.
            if isUnderReview(id) { return nil }
            return .finished(question: question(from: id))
        case .crashed, .dormant: return .closed
        case .exited: return errand.needsYou ? nil : .broken(String(localized: "Se cerró a medias"))
        }
    }

    private func branchSight(of errand: Errand) -> ErrandSight? {
        guard let branch = errandBranch(errand) else { return nil }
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

    /// Lo que no avisa por su cuenta. De noche nada: hay un solo aviso, al final. En una carrera sí, si te
    /// necesita: lo que se calla es que terminó una.
    func isQuiet(_ session: UUID, status: SessionStatus) -> Bool {
        // La que revisa no avisa que terminó: lo cuenta la revisada.
        if let review = reviews.first(where: { $0.value.readerId == session }) {
            return status == .waiting || isQuiet(review.key, status: status)
        }
        if night.errands.contains(where: { $0.sessionId == session && (night.isOn || $0.isBusy) }) { return true }
        guard status == .waiting, races.contains(where: { $0.endedAt == nil && $0.entries.contains { $0.sessionId == session } }) else { return false }
        return question(from: session) == nil
    }

    /// Preparar la rama de un encargo tampoco avisa.
    func isQuiet(branch: Branch) -> Bool {
        allErrands.contains { $0.isBusy && $0.sessionId == nil && $0.branchName == branch.name }
    }

    func noteReview(_ result: ReviewResult, of session: UUID) {
        guard let errand = allErrands.first(where: { $0.sessionId == session }) else { return }
        changeErrand(errand.id) { $0.review = result }
    }

    // MARK: - Lo que cambió

    /// Te espera o terminó: cuánto cambió hasta ahí.
    func countChanges(of errand: Errand) {
        guard let base = errand.baseCommit, let folder = errandBranch(errand)?.worktreePath else { return }
        let git = self.git
        Task {
            guard let count = await Task.detached(priority: .utility, operation: { git.changes(since: base, in: folder)?.count }).value else { return }
            changeErrand(errand.id) { $0.counted(count) }
        }
    }

    /// Abre todo lo que cambió un encargo, también lo que ya dejó en commits.
    func showChanges(of errand: Errand) {
        guard let base = errand.baseCommit, let folder = errandBranch(errand)?.worktreePath else { return }
        let git = self.git
        Task {
            guard let changes = await Task.detached(priority: .userInitiated, operation: { git.changes(since: base, in: folder) }).value else {
                alert = AppAlert(title: String(localized: "No pude leer los cambios"), message: String(localized: "git no contestó en «\(folder)»."))
                return
            }
            closeErrandSheets { [self] in
                if changes.changes.isEmpty { showNotice(String(localized: "No cambió ningún archivo")) } else { diffTarget = .make(directory: folder, changes: changes) }
            }
        }
    }

    /// Cierra la lista y va a la sesión de un encargo.
    func openErrand(_ errand: Errand) {
        guard let id = errand.sessionId, sessionContext(id) != nil else { return }
        closeErrandSheets()
        HiveNavigator.reveal(self, session: id)
    }

    /// Cierra la lista o la carrera. `next` puede abrir otra hoja: espera a que esta termine de cerrarse.
    func closeErrandSheets(then next: (() -> Void)? = nil) {
        guard showsNight || raceTarget != nil else {
            next?()
            return
        }
        afterErrandSheet = next
        showsNight = false
        raceTarget = nil
    }

    func errandSheetClosed() {
        let next = afterErrandSheet
        afterErrandSheet = nil
        next?()
    }
}

/// Cómo van varios encargos, en una línea.
struct ErrandSummary {
    let done: Int, needYou: Int, failed: Int, working: Int, paused: Int, waiting: Int

    init(_ errands: [Errand]) {
        done = errands.count { $0.phase == .done }
        needYou = errands.count(where: \.needsYou)
        failed = errands.count { $0.phase == .failed || $0.phase == .tooLong }
        working = errands.count(where: \.isBusy)
        paused = errands.count { $0.phase == .paused }
        waiting = errands.count { $0.phase == .waiting }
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
