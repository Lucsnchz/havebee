import Foundation
@testable import HiveCore
import Testing
@testable import HiveKit

/// Un repo de verdad y agentes de mentira que cambian archivos en su copia.
@MainActor
final class RaceWorld {
    let world = TestWorld()
    let repo = GitRepo(name: "tienda")
    var store: AppStore
    let projectId: UUID

    init(_ kinds: [SessionKind] = [.claude, .codex], command: String? = nil) async throws {
        store = world.makeStore()
        await store.addProject(at: repo.path)
        projectId = try #require(store.repoProjects.first?.id)
        store.startRace(Race(projectId: projectId, prompt: "Arreglá el buscador", runners: kinds.map { ($0, nil) }, permissions: .auto, command: command))
    }

    var race: Race { store.races[0] }
    var phases: [Errand.Phase] { race.entries.map(\.phase) }

    func tick(_ seconds: Int = 1) {
        for _ in 0..<seconds {
            world.advance(1)
            store.tick()
        }
    }

    func session(_ index: Int) throws -> Session { try #require(race.entries[index].sessionId.flatMap { store.sessionContext($0) }).session }
    func folder(_ index: Int) throws -> String { try #require(store.errandBranch(race.entries[index])?.worktreePath) }

    /// Hasta que todas estén abiertas y trabajando.
    func start() async throws {
        #expect(await waitUntil {
            store.tick()
            return race.entries.allSatisfy { $0.sessionId != nil }
        })
        for index in race.entries.indices {
            let session = try session(index)
            if session.kind == .codex {
                store.handle(AgentSignal(app: "codex", state: .working), from: try #require(store.runtimes[session.id]?.terminal), session: session.id)
            } else {
                store.handle([HiveEvent(sessionId: session.id, source: session.kind.rawValue, name: "UserPromptSubmit", payload: ["prompt": "Arreglá el buscador"])])
            }
        }
        tick()
    }

    func finish(_ index: Int, _ answer: String = "Listo.") throws {
        let session = try session(index)
        guard session.kind == .codex else {
            store.handle([HiveEvent(sessionId: session.id, source: session.kind.rawValue, name: "Stop", payload: ["last_assistant_message": .string(answer)])])
            return tick()
        }
        store.handle(AgentSignal(app: "codex", state: .done), from: try #require(store.runtimes[session.id]?.terminal), session: session.id)
        store.handle([HiveEvent(sessionId: session.id, source: "codex", name: "", payload: [
            "type": "agent-turn-complete", "thread-id": "t-1", "last-assistant-message": .string(answer)])])
        tick()
    }
}

@MainActor
@Suite("Store: carreras")
struct StoreRaceTests {
    @Test("Salen del mismo commit, trabajan a la vez cada una en su copia, y al final hay un solo aviso")
    func sameCommit() async throws {
        let w = try await RaceWorld()
        let selection = w.store.selection
        try await w.start()
        #expect(w.phases == [.working, .working] && w.world.processes.launches.count == 2)
        #expect(w.race.entries.map(\.branchName) == ["arregla-el-buscador-claude", "arregla-el-buscador-codex"])
        let head = try #require(w.repo.git.revision("HEAD", in: w.repo.path))
        #expect(w.race.baseCommit == head && w.race.entries.map(\.baseCommit) == [head, head])
        for index in 0...1 { #expect(w.repo.git.revision("HEAD", in: try w.folder(index)) == head) }
        #expect(w.store.selection == selection && w.store.isBusyForRestart)

        try "uno\n".write(toFile: w.folder(0) + "/uno.txt", atomically: true, encoding: .utf8)
        try w.finish(0)
        #expect(w.world.notifier.posts.isEmpty)
        try w.finish(1, "¿Cuál preferís?")
        #expect(w.phases == [.done, .question])
        #expect(await waitUntil { w.race.entries.allSatisfy { $0.changes != nil } })
        #expect(w.race.entries.map { $0.changes?.files } == [1, 0])
        // La que te pregunta avisa; que terminó la carrera, también.
        #expect(w.world.notifier.posts.map(\.body) == ["¿Cuál preferís?", "1 hecha · 1 te espera"])
    }

    @Test("Quedarte con una archiva las otras sin borrar nada, y se puede deshacer")
    func choose() async throws {
        let w = try await RaceWorld()
        try await w.start()
        try w.finish(0)
        let others = try w.session(1).id, folder = try w.folder(1)
        try "dos\n".write(toFile: folder + "/dos.txt", atomically: true, encoding: .utf8)
        w.store.chooseInRace(w.race, w.race.entries[0])
        #expect(w.store.selection == .session(try w.session(0).id))
        #expect(w.store.sessionContext(others)?.session.isArchived == true)
        #expect(try w.session(0).isArchived == false)
        w.tick(5)
        #expect(FileManager.default.fileExists(atPath: folder + "/dos.txt") && w.store.races.count == 1)
        w.store.undoAction?.undo?()
        #expect(w.race.chosen == nil && w.store.sessionContext(others)?.session.isArchived == false)

        w.store.chooseInRace(w.race, w.race.entries[0])
        let branch = try #require(w.store.errandBranch(w.race.entries[1]))
        // Quitás la rama de la otra con la confirmación de siempre: ya no queda nada que decidir.
        #expect(await w.store.performRemove(.branch(branch.id)))
        w.tick()
        #expect(w.store.races.isEmpty)
    }

    @Test("La comprobación corre en cada copia cuando terminan todas, y dice cuál pasa")
    func checks() async throws {
        let w = try await RaceWorld(command: "test -f uno.txt")
        try await w.start()
        try "uno\n".write(toFile: w.folder(0) + "/uno.txt", atomically: true, encoding: .utf8)
        try w.finish(0)
        w.tick(3)
        #expect(w.store.commandRuns.isEmpty)
        try w.finish(1)
        let first = try #require(w.store.checkRun(of: w.race.entries[0]))
        let folder = try w.folder(0)
        #expect(first.command == "test -f uno.txt" && samePath(first.directory, folder) && w.store.checkRun(of: w.race.entries[1]) == nil)
        first.running = false
        first.exitCode = 0
        w.tick(2)
        let second = try #require(w.store.checkRun(of: w.race.entries[1]))
        second.running = false
        second.exitCode = 1
        w.tick(2)
        #expect(w.race.checks == [w.race.entries[0].id: .passed, w.race.entries[1].id: .failed])
        #expect(w.world.notifier.posts.map(\.body) == ["2 hechas"])
        w.store.recheck(w.race.entries[1], in: w.race)
        w.tick()
        #expect(w.store.checkRun(of: w.race.entries[1])?.running == true && w.store.commandRuns.count == 2)
    }

    @Test("Si Havebee se cierra a mitad, al volver no se repite ningún pedido ni se pierde ninguno")
    func reopens() async throws {
        let w = try await RaceWorld([.claude, .codex, .claude])
        #expect(await waitUntil {
            w.store.tick()
            return w.race.entries[0].sessionId != nil
        })
        let first = w.race.entries[0].sessionId
        // Lo que git ya estaba haciendo termina igual, aunque Havebee se cierre.
        #expect(await waitUntil { w.store.errandBranch(w.race.entries[1]) != nil })
        w.store.saveNow()
        w.store = w.world.makeStore()
        await w.store.refreshGitNow()
        #expect(await waitUntil {
            w.store.tick()
            return w.race.entries.allSatisfy { $0.sessionId != nil }
        })
        #expect(w.race.entries[0].sessionId == first && Set(w.race.entries.compactMap(\.sessionId)).count == 3)
        #expect(Set(w.race.entries.compactMap(\.branchName)) == ["arregla-el-buscador-claude", "arregla-el-buscador-codex", "arregla-el-buscador-claude-2"])
        let project = try #require(w.store.project(w.projectId))
        #expect(project.branches.count == 4 && project.allSessions.count == 3)
    }

    @Test("Frenarla corta las que siguen y deja lo hecho")
    func stop() async throws {
        let w = try await RaceWorld()
        try await w.start()
        try w.finish(0)
        w.store.stopRace(w.race)
        w.tick(3)
        #expect(w.phases == [.done, .failed] && !w.race.isRunning)
        #expect(FileManager.default.fileExists(atPath: try w.folder(1)))
        w.store.removeRace(w.race)
        #expect(w.store.races.isEmpty && w.store.project(w.projectId)?.branches.count == 3)
    }

    @Test("Al despertar la Mac no se comprueba nada mientras una sigue a mitad")
    func wakesUp() async throws {
        let w = try await RaceWorld([.claude, .claude], command: "true")
        try await w.start()
        try w.finish(0)
        w.world.advance(8 * 3600)
        w.tick(30)
        #expect(w.phases == [.done, .working] && w.store.commandRuns.isEmpty && w.world.notifier.posts.isEmpty)
        try w.finish(1)
        #expect(w.phases == [.done, .done] && w.store.commandRuns.count == 1)
    }

    @Test("Frenar también corta la comprobación, y después se puede sacar")
    func stopsTheCheck() async throws {
        let w = try await RaceWorld(command: "sleep 100")
        try await w.start()
        try w.finish(0)
        try w.finish(1)
        let run = try #require(w.store.checkRun(of: w.race.entries[0]))
        #expect(w.race.isRunning)
        w.store.stopRace(w.race)
        w.tick(3)
        #expect(run.stopRequested && !w.race.isRunning && w.store.commandRuns.count == 1)
        #expect(w.race.entries.allSatisfy { w.race.checks[$0.id] == .stopped })
        w.store.removeRace(w.race)
        #expect(w.store.races.isEmpty)
    }

    @Test("Antes de quedarte con una avisa si a otra se le corta algo")
    func losesWork() async throws {
        let w = try await RaceWorld()
        try await w.start()
        try w.finish(0)
        #expect(w.store.losesWork(in: w.race, choosing: w.race.entries[0]) && !w.store.losesWork(in: w.race, choosing: w.race.entries[1]))
        try w.finish(1)
        #expect(!w.store.losesWork(in: w.race, choosing: w.race.entries[0]))
        // Terminó, pero le pediste algo más o le estás escribiendo.
        let rt = try #require(w.store.runtimes[try w.session(0).id])
        rt.terminal?.sendInput(Array("agregá".utf8)[...])
        #expect(w.store.losesWork(in: w.race, choosing: w.race.entries[1]))
        w.store.handle([HiveEvent(sessionId: rt.sessionId, source: "claude", name: "UserPromptSubmit", payload: ["prompt": "Arreglá el buscador"])])
        #expect(w.store.losesWork(in: w.race, choosing: w.race.entries[1]))
        #expect(AppStore.raceNotificationId != AppStore.nightNotificationId)
    }
}
