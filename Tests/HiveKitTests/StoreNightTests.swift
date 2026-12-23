import Foundation
@testable import HiveCore
import Testing
@testable import HiveKit

/// Un repo de verdad, agentes de mentira y un reloj que avanza cuando se le pide.
@MainActor
private final class NightWorld {
    let world = TestWorld()
    let repo = GitRepo(name: "tienda")
    var store: AppStore
    let projectId: UUID

    init(_ kinds: [SessionKind] = [.claude, .codex], files: [String: String] = [:]) async throws {
        for (name, text) in files { repo.write(name, text) }
        if !files.isEmpty { repo.commit("Más archivos") }
        store = world.makeStore()
        await store.addProject(at: repo.path)
        projectId = try #require(store.repoProjects.first?.id)
        for (index, kind) in kinds.enumerated() {
            store.addErrand(Errand(projectId: projectId, kind: kind, start: SessionStart(prompt: "Arreglá la página \(index + 1)", permissions: .auto)))
        }
    }

    var errands: [Errand] { store.night.errands }
    var phases: [Errand.Phase] { errands.map(\.phase) }

    func tick(_ seconds: Int = 1) {
        for _ in 0..<seconds {
            world.advance(1)
            store.tick()
        }
    }

    func session(_ index: Int) throws -> Session {
        try #require(errands[index].sessionId.flatMap { store.sessionContext($0) }).session
    }

    func runtime(_ index: Int) throws -> SessionRuntime { try #require(store.runtimes[try session(index).id]) }

    /// Espera a que git cree la rama del encargo y se abra su sesión.
    func opens(_ index: Int) async throws {
        #expect(await waitUntil {
            store.tick()
            return errands[index].sessionId != nil
        })
        event(try session(index), "UserPromptSubmit")
        tick()
    }

    func event(_ session: Session, _ name: String, _ payload: JSONValue = [:]) {
        guard session.kind == .codex else {
            return store.handle([HiveEvent(sessionId: session.id, source: session.kind.rawValue, name: name, payload: payload)])
        }
        guard let terminal = store.runtimes[session.id]?.terminal else { return }
        if name == "UserPromptSubmit" { store.handle(AgentSignal(app: "codex", state: .working), from: terminal, session: session.id) }
    }

    func finish(_ index: Int, _ answer: String = "Listo.") throws {
        let session = try session(index)
        guard session.kind == .codex else { return event(session, "Stop", ["last_assistant_message": .string(answer)]) }
        let terminal = try #require(store.runtimes[session.id]?.terminal)
        store.handle(AgentSignal(app: "codex", state: .done), from: terminal, session: session.id)
        store.handle([HiveEvent(sessionId: session.id, source: "codex", name: "", payload: [
            "type": "agent-turn-complete", "thread-id": "t-1", "last-assistant-message": .string(answer)])])
    }

    /// Havebee se cae y se vuelve a abrir.
    func reopen() async {
        store.saveNow()
        store = world.makeStore()
        await store.refreshGitNow()
    }
}

@MainActor
@Suite("Store: trabajo de noche")
struct StoreNightTests {
    @Test("De a una, cada una en su rama y su carpeta, sin sacarte de donde estás; al final, un solo aviso")
    func wholeNight() async throws {
        let w = try await NightWorld()
        let selection = w.store.selection
        w.store.beginNight()
        #expect(w.world.isKeptAwake)
        try await w.opens(0)
        #expect(w.phases == [.working, .waiting])
        let first = try #require(w.store.project(w.projectId)?.branches.first { $0.name == "arregla-la-pagina-1" })
        #expect(first.mode == .worktree && w.world.processes.launches.count == 1)
        let launch = try #require(w.world.processes.launches.first)
        #expect(samePath(launch.directory, try #require(first.worktreePath)))
        #expect(launch.args.suffix(2) == ["--", "Arreglá la página 1"] && launch.args.contains("auto"))
        #expect(w.errands[0].baseCommit == w.repo.git.revision("HEAD", in: w.repo.path))

        try w.finish(0)
        try await w.opens(1)
        #expect(w.phases == [.done, .working])
        #expect(w.world.processes.launches.count == 2 && w.world.isKeptAwake)
        #expect(w.world.notifier.posts.isEmpty)
        try w.finish(1)
        w.tick(10)
        #expect(w.phases == [.done, .done])
        #expect(!w.store.night.isOn && !w.world.isKeptAwake)
        #expect(w.store.selection == selection && w.store.focusTerminalRequest == nil)
        #expect(w.world.notifier.posts.map(\.body) == ["2 hechas"])
        // Nada se sube ni se junta: la rama principal queda igual.
        #expect(w.repo.sh("git log --oneline main").stdout.split(separator: "\n").count == 1)
    }

    @Test("Un permiso o una pregunta te esperan, sin contestar nada, y sigue la próxima")
    func needsYou() async throws {
        let w = try await NightWorld([.claude, .claude, .claude])
        w.store.beginNight()
        try await w.opens(0)
        w.event(try w.session(0), "PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "rm -rf build"]])
        w.tick()
        try await w.opens(1)
        try w.finish(1, "Hay dos maneras.\n\n¿Cuál preferís?")
        w.tick()
        try await w.opens(2)
        #expect(w.phases == [.permission, .question, .working])
        #expect(w.errands[0].note?.isEmpty == false && w.errands[1].note == "¿Cuál preferís?")
        #expect(try w.runtime(0).status == .attention)
        try w.finish(2)
        w.tick()
        #expect(w.world.notifier.posts.map(\.body) == ["1 hecha · 2 te esperan"])
        // A la mañana le contestás.
        w.event(try w.session(1), "UserPromptSubmit")
        w.tick()
        try w.finish(1)
        w.tick()
        #expect(w.phases[1] == .done)
    }

    @Test("Claude en el límite espera y sigue sola; la otra no se le adelanta")
    func limit() async throws {
        let w = try await NightWorld([.claude, .claude])
        w.store.beginNight()
        try await w.opens(0)
        w.event(try w.session(0), "StopFailure", ["error": "rate_limit"])
        w.tick(30)
        #expect(w.phases == [.paused, .waiting])
        #expect(w.store.night.isOn == false || w.store.night.hold != nil)
    }

    @Test("Codex se corta en el límite: espera a que se libere y se le pide que siga")
    func codexLimit() async throws {
        let w = try await NightWorld([.codex])
        w.store.beginNight()
        try await w.opens(0)
        let rt = try w.runtime(0)
        let release = w.world.now + 3600
        w.store.warnAboutUsage([UsageSnapshot(agent: .codex, contextPercent: nil, limits: [.init(windowMinutes: 300, usedPercent: 100, resetsAt: release)],
                                              updatedAt: w.world.now)])
        w.store.handle(AgentSignal(app: "codex", state: .error, message: "usage limit"), from: try #require(rt.terminal), session: rt.sessionId)
        w.tick()
        #expect(w.phases == [.paused] && w.errands[0].until == release)
        w.world.advance(3700)
        w.tick(2)
        #expect(w.phases == [.working])
    }

    @Test("Si Havebee se cae, sigue la misma conversación y no manda el pedido otra vez")
    func crash() async throws {
        let w = try await NightWorld([.claude, .claude])
        w.store.beginNight()
        try await w.opens(0)
        let session = try w.session(0)
        let folder = w.world.agents.claudeConfigDir.appendingPathComponent("projects/-tienda")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "{}\n".write(to: folder.appendingPathComponent("\(try #require(session.agentSessionId)).jsonl"), atomically: true, encoding: .utf8)
        await w.reopen()
        #expect(w.store.night.isOn && w.phases == [.working, .waiting])
        w.tick(3)
        #expect(w.world.processes.launches.count == 2)
        let args = try #require(w.world.processes.launches.last).args
        #expect(args.first == "--resume" && !args.contains("Arreglá la página 1"))
        #expect(try w.session(0).id == session.id && w.phases == [.working, .waiting])
        try w.finish(0)
        try await w.opens(1)
        #expect(w.phases == [.done, .working])
    }

    @Test("Una que no frena a las 2 horas se detiene, y su conversación queda")
    func endless() async throws {
        let w = try await NightWorld([.claude])
        w.store.night.settings.maxHours = 1
        w.store.beginNight()
        try await w.opens(0)
        let rt = try w.runtime(0)
        for _ in 0..<4000 where w.phases == [.working] {
            w.world.advance(1)
            rt.lastOutput = w.world.now
            w.store.tick()
        }
        #expect(w.errands[0].worked >= 3600)
        // Esc la frenó.
        #expect(rt.status == .waiting && w.phases == [.stopping])
        w.tick()
        #expect(w.phases == [.tooLong] && !w.store.night.isOn)
        #expect(w.store.sessionContext(rt.sessionId) != nil)
    }

    @Test("Sin poder crear la rama, lo dice y sigue con la otra")
    func brokenBranch() async throws {
        let w = try await NightWorld([.claude, .claude])
        w.store.night.errands[0].base = "no-existe"
        w.store.beginNight()
        #expect(await waitUntil {
            w.store.tick()
            return w.phases[0] == .failed
        })
        #expect(w.errands[0].note?.isEmpty == false)
        try await w.opens(1)
        #expect(w.phases == [.failed, .working] && w.store.alert == nil)
    }

    @Test("Con batería no empieza ninguna ni la deja despierta")
    func battery() async throws {
        let w = try await NightWorld()
        w.world.pluggedIn = false
        w.store.beginNight()
        w.tick(5)
        #expect(w.phases == [.waiting, .waiting] && w.store.night.hold == .battery && !w.world.isKeptAwake)
    }

    @Test("La lista se guarda aparte, y vuelve al abrir")
    func saved() async throws {
        let w = try await NightWorld()
        let third = Errand(projectId: w.projectId, kind: .grok, start: SessionStart(prompt: "Otra"))
        w.store.addErrand(third)
        w.store.moveErrand(third.id, to: w.errands[0].id)
        w.store.removeErrand(w.errands[1].id)
        await w.reopen()
        #expect(w.errands.map(\.kind) == [.grok, .codex] && !w.store.night.isOn)
    }

    @Test("La rama sale de la de esta computadora si tiene commits sin subir, y del remoto si está atrasada")
    func base() throws {
        let repo = GitRepo()
        #expect(AutomaticBranch.base(in: repo.path, head: "main", git: repo.git) == "main")
        _ = repo.addRemote()
        #expect(AutomaticBranch.base(in: repo.path, head: "main", git: repo.git) == "origin/main")
        repo.write("a.txt", "a")
        repo.commit("Sin subir")
        #expect(AutomaticBranch.base(in: repo.path, head: "main", git: repo.git) == "main")
        repo.sh("git push -q && git reset -q --hard HEAD~1")
        #expect(AutomaticBranch.base(in: repo.path, head: "main", git: repo.git) == "origin/main")
    }

    @Test("Nombres de rama que se entienden y no chocan")
    func names() {
        #expect(AutomaticBranch.name(for: "¡Agregá validación de stock!", taken: []) == "agrega-validacion-de-stock")
        #expect(AutomaticBranch.name(for: "Agregar stock", taken: ["agregar-stock", "Agregar-Stock-2"]) == "agregar-stock-3")
        #expect(AutomaticBranch.name(for: "arreglos", taken: ["arreglos/uno"]) == "arreglos-2")
        #expect(AutomaticBranch.name(for: "日本語", suffix: "-codex", taken: []) == "tarea-codex")
        #expect(AutomaticBranch.name(for: String(repeating: "larguísimo ", count: 9), taken: []).count <= AutomaticBranch.maxLength)
    }
}
