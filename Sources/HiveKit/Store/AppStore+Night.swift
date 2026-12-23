import Foundation
import HiveCore

/// El trabajo de noche (ver `NightShift`). Crear la rama, abrir la sesión y mirar cómo va es igual para todos los
/// encargos: está en `AppStore+Errands`.
extension AppStore {
    /// El aviso del final no es de una sesión: tocarlo abre el Inicio.
    static let nightNotificationId = UUID(uuidString: "A0C0C0A0-0000-4000-8000-000000000003")!

    // MARK: - Lo que hacés vos

    func addErrand(_ errand: Errand) {
        night.errands.append(errand)
        saveNight()
    }

    /// Cambia uno que todavía no empezó. Falso si ya no se puede.
    func updateErrand(_ errand: Errand) -> Bool {
        guard let index = night.errands.firstIndex(where: { $0.id == errand.id && $0.phase == .waiting }) else { return false }
        night.errands[index] = errand
        saveNight()
        return true
    }

    /// Frena uno que está en curso y sigue con el próximo. Su rama y su conversación quedan.
    func stopErrand(_ id: UUID) {
        guard let errand = night.errands.first(where: { $0.id == id }), errand.canStop else { return }
        if let session = errand.sessionId {
            stop(session)
        } else if let run = errandBranch(errand).flatMap({ preparationRuns[$0.id] }) {
            stopRun(run)
        }
        night.change(id) { $0.cancel() }
        saveNight()
        keepAwake()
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
        let kind = night.errands.last?.kind ?? Errand.agents.first { availability.isInstalled($0) } ?? .claude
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

    func loadNight() {
        guard let data = try? Data(contentsOf: environment.paths.nightFile),
              let saved = try? JSONDecoder().decode(NightShift.self, from: data) else { return }
        night = saved
        // Con la rama en el estado guardado, quedó creada entera. Si no, se empieza de nuevo con otra.
        for index in night.errands.indices { night.errands[index].recover(branchExists: errandBranch(night.errands[index]) != nil) }
    }

    func saveNight() { saveErrands(night, to: environment.paths.nightFile, failure: String(localized: "No pude guardar el trabajo de noche")) }

    // MARK: - Un paso

    /// Uno por segundo, mientras la Mac esté despierta.
    func tickNight(now: Date) {
        guard night.isOn || night.errands.contains(where: { $0.phase != .waiting && !$0.isOver }) else { return }
        let phases = night.errands.map(\.phase), wasOn = night.isOn
        var sights: [UUID: ErrandSight] = [:]
        for errand in night.errands where !errand.isOver { sights[errand.id] = sight(of: errand, now: now) }
        let orders = night.step(.init(now: now, isPlugged: environment.isPluggedIn(), isBranching: !errandBranches.isEmpty, sights: sights, budgets: night.isOn ? nightBudgets(now: now) : [:]))
        errandTicks += 1
        // Primero queda anotado: si Havebee se cae en el medio, no se repite ninguno.
        if phases != night.errands.map(\.phase) || wasOn != night.isOn || errandTicks.isMultiple(of: Self.errandSaveInterval) { saveNight() }
        for order in orders {
            if order == .ended { announceNightEnd() } else { carryOut(order) }
        }
        for (errand, before) in zip(night.errands, phases) where errand.phase != before && (errand.isOver || errand.needsYou) { countChanges(of: errand) }
        keepAwake()
    }

    // MARK: - Lo que se ve

    func nightBudget(_ kind: SessionKind, now: Date) -> NightShift.Budget { .init(lastUsage[kind], now: now) }

    /// Las IAs instaladas que ya usaste o elegiste: con otra podría faltar iniciar sesión.
    private func nightBudgets(now: Date) -> [SessionKind: NightShift.Budget] {
        let chosen = Set(night.errands.map(\.kind)), used = Set(projects.flatMap(\.allSessions).filter { $0.agentSessionId != nil }.map(\.kind))
        var budgets: [SessionKind: NightShift.Budget] = [:]
        for kind in Errand.agents where chosen.contains(kind) || used.contains(kind) {
            guard let binary = kind.binary, environment.processes.resolve(binary, path: currentPATH) != nil else { continue }
            budgets[kind] = nightBudget(kind, now: now)
        }
        return budgets
    }

    private func keepAwake() {
        environment.keepAwake((night.isOn || night.isWorking) && environment.isPluggedIn())
    }

    private func announceNightEnd() {
        environment.notifier.post(sessionId: Self.nightNotificationId, title: String(localized: "Terminó el trabajo de noche"), subtitle: "",
                                  body: ErrandSummary(night.errands).text, kind: .info)
    }
}
