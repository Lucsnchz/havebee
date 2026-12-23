import Foundation
import HiveCore

/// Las carreras (ver `Race`): el mismo pedido a varias IAs, para quedarte con el mejor resultado.
extension AppStore {
    /// No es el de la noche: si terminan las dos, un aviso no reemplaza al otro.
    static let raceNotificationId = UUID(uuidString: "A0C0C0A0-0000-4000-8000-000000000004")!

    // MARK: - Lo que hacés vos

    func startRace(_ race: Race) {
        races.append(race)
        saveRaces()
        findRaceBase(race.id)
    }

    /// Te quedás con una: las otras se archivan. No se borra nada, y se puede deshacer.
    func chooseInRace(_ race: Race, _ winner: Errand) {
        guard let index = races.firstIndex(where: { $0.id == race.id }), races[index].chosen == nil else { return }
        races[index].choose(winner.id)
        saveRaces()
        let others = races[index].others.compactMap(\.sessionId).filter { sessionContext($0)?.session.isArchived == false }
        let now = environment.now()
        for id in others {
            stopArchived(id)
            projects.updateSession(id) { $0.archivedAt = now }
        }
        scheduleSave()
        openErrand(winner)
        offerUndo(String(localized: "Te quedaste con \(winner.runnerName)")) { [weak self] in
            guard let self else { return }
            if let index = races.firstIndex(where: { $0.id == race.id }) { races[index].choose(nil) }
            saveRaces()
            for id in others { restoreArchived(id, select: false) }
        }
    }

    /// Si al quedarte con una se corta algo de otra: no terminó, o terminó y la seguiste usando.
    func losesWork(in race: Race, choosing winner: Errand) -> Bool {
        race.others(than: winner.id).contains { errand in
            guard errand.isOver else { return true }
            guard let rt = errand.sessionId.flatMap({ runtimes[$0] }), rt.isRunning else { return false }
            return [.working, .attention, .paused].contains(rt.status) || rt.draft.hasAnyLetter
        }
    }

    /// Frena las que siguen trabajando, y la comprobación.
    func stopRace(_ race: Race) {
        if let run = race.checking.flatMap({ raceChecks[$0] }) { stopRun(run) }
        changeRace(race.id) { $0.stopChecks() }
        for errand in race.entries where errand.isBusy || errand.phase == .waiting {
            if let session = errand.sessionId { stop(session) }
            changeRace(race.id) { $0.change(errand.id) { $0.cancel() } }
        }
    }

    /// La saca del Inicio. Las ramas y las sesiones quedan.
    func removeRace(_ race: Race) {
        guard !race.isRunning else { return }
        races.removeAll { $0.id == race.id }
        if raceTarget == .race(race.id) { raceTarget = nil }
        saveRaces()
    }

    func recheck(_ errand: Errand, in race: Race) { changeRace(race.id) { $0.recheck(errand.id) } }

    /// La salida de su comprobación, si todavía está abierta.
    func checkRun(of errand: Errand) -> CommandRun? { raceChecks[errand.id].flatMap { id in commandRuns.first { $0.id == id } } }

    private func changeRace(_ id: UUID, _ body: (inout Race) -> Void) {
        guard let index = races.firstIndex(where: { $0.id == id }) else { return }
        body(&races[index])
        saveRaces()
    }

    // MARK: - Guardar

    func loadRaces() {
        guard let data = try? Data(contentsOf: environment.paths.racesFile), let saved = try? JSONDecoder().decode([Lossy<Race>].self, from: data) else { return }
        races = saved.compactMap(\.value)
        for index in races.indices {
            for errand in races[index].entries { races[index].change(errand.id) { $0.recover(branchExists: errandBranch($0) != nil) } }
        }
        for race in races where race.baseCommit == nil { findRaceBase(race.id) }
    }

    func saveRaces() { saveErrands(races, to: environment.paths.racesFile, failure: String(localized: "No pude guardar la carrera")) }

    /// Todas salen del mismo commit: se busca una sola vez, antes de crear la primera rama.
    private func findRaceBase(_ id: UUID) {
        guard let race = races.first(where: { $0.id == id }), let project = project(race.projectId) else { return }
        let git = self.git, head = mainHead(of: project.id)
        Task {
            let commit = await Task.detached(priority: .userInitiated) {
                _ = git.fetch(project.path, timeout: 10)
                return git.revision(race.base ?? AutomaticBranch.base(in: project.path, head: head, git: git), in: project.path)
            }.value
            if let commit {
                changeRace(id) { $0.starts(from: commit) }
            } else {
                changeRace(id) { race in
                    for errand in race.entries { race.change(errand.id) { $0.cancel(String(localized: "No encontré el commit del que tenían que salir")) } }
                }
            }
        }
    }

    // MARK: - Un paso

    func tickRaces(now: Date) {
        for index in races.indices.reversed() {
            let before = races[index]
            // Elegiste, y ya no queda ninguna rama de las otras: no hay más que decidir.
            if before.chosen != nil, before.others.allSatisfy({ errandBranch($0) == nil }) {
                races.remove(at: index)
                saveRaces()
                continue
            }
            guard before.chosen == nil, before.isRunning || before.entries.contains(where: { $0.phase != .done }) || before.endedAt == nil
                || (before.command != nil && before.entries.contains { $0.phase == .done && before.checks[$0.id] == nil }) else { continue }
            var sights: [UUID: ErrandSight] = [:]
            for errand in before.entries where !errand.isOver || (errand.phase == .failed && errand.sessionId != nil) { sights[errand.id] = sight(of: errand, now: now) }
            if let errand = before.checking, let result = checkResult(of: errand) { races[index].checked(errand, result) }
            let orders = races[index].step(now: now, sights: sights)
            errandTicks += 1
            if before.entries.map(\.phase) != races[index].entries.map(\.phase) || !orders.isEmpty || before.checks != races[index].checks
                || errandTicks.isMultiple(of: Self.errandSaveInterval) { saveRaces() }
            let race = races[index]
            for order in orders {
                switch order {
                case .check(let id): check(id, in: race)
                case .ended: announceEnd(of: race)
                default: carryOut(order)
                }
            }
            for (errand, old) in zip(race.entries, before.entries) where errand.phase != old.phase && (errand.isOver || errand.needsYou) { countChanges(of: errand) }
        }
    }

    private func check(_ id: UUID, in race: Race) {
        if let old = raceChecks[id] { closeRun(old) }
        guard let errand = race.entries.first(where: { $0.id == id }), let command = race.command, let branch = errandBranch(errand) else { return }
        raceChecks[id] = runScript(name: String(localized: "Comprobar \(branch.name)"), command: command, projectId: race.projectId, branchId: branch.id, quietly: true)
    }

    /// nil: sigue corriendo.
    private func checkResult(of errand: UUID) -> Race.Check? {
        guard let run = raceChecks[errand].flatMap({ id in commandRuns.first { $0.id == id } }) else { return .stopped }
        if run.running { return nil }
        return run.stopRequested ? .stopped : run.exitCode == 0 ? .passed : .failed
    }

    private func announceEnd(of race: Race) {
        let summary = ErrandSummary(race.entries).text
        environment.notifier.post(sessionId: Self.raceNotificationId, title: String(localized: "Terminó la carrera"), subtitle: race.title, body: summary, kind: .info)
    }
}

/// Qué muestra la hoja de carreras.
enum RaceTarget: Identifiable, Hashable {
    case new
    case race(UUID)

    var id: Self { self }
}

extension Errand {
    /// «Claude» o «Claude · opus», para distinguir dos de la misma IA.
    var runnerName: String { [kind.defaultName, start.model].compactMap(\.self).joined(separator: " · ") }
}
