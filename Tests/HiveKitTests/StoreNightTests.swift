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
        event(try session(index), "UserPromptSubmit", ["prompt": .string(try session(index).start?.prompt ?? "")])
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
        // Todavía no se sabe cuándo se libera: se espera igual.
        #expect(w.store.night.isOn && w.store.night.hold == .limit(until: nil) && w.world.isKeptAwake)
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

    @Test("Al despertar la Mac, una que quedó callada a mitad no figura lista ni deja empezar otra")
    func wakesUp() async throws {
        let w = try await NightWorld([.claude, .claude])
        w.store.beginNight()
        try await w.opens(0)
        w.world.advance(8 * 3600)
        w.tick(30)
        #expect(try w.runtime(0).status == .waiting && w.phases == [.working, .waiting])
        #expect(w.world.processes.launches.count == 1)
        // Sigue, y recién cuando lo dice está lista.
        w.event(try w.session(0), "PreToolUse", ["tool_name": "Bash"])
        w.tick()
        #expect(w.phases[0] == .working)
        try w.finish(0)
        w.tick()
        #expect(w.phases[0] == .done)
    }

    @Test("Con pruebas corriendo de fondo todavía no terminó; con un servidor, no se espera para siempre")
    func backgroundCommands() async throws {
        let w = try await NightWorld([.claude])
        w.store.beginNight()
        try await w.opens(0)
        w.event(try w.session(0), "Stop", ["last_assistant_message": "Corro las pruebas y sigo.",
                                           "background_tasks": [["id": "1", "type": "shell", "status": "running"]]])
        #expect(try w.runtime(0).backgroundCommands == 1)
        w.tick(590)
        #expect(w.phases == [.working])
        w.tick(20)
        #expect(w.phases == [.done])
    }

    @Test("Si la frenás con Esc queda para vos, no como lista", arguments: [SessionKind.claude, .codex])
    func youStopIt(kind: SessionKind) async throws {
        let w = try await NightWorld([kind, .claude])
        w.store.beginNight()
        try await w.opens(0)
        let rt = try w.runtime(0), terminal = try #require(rt.terminal)
        terminal.sendInput([0x1B])
        if kind == .codex { w.store.handle(AgentSignal(app: "codex", state: .idle), from: terminal, session: rt.sessionId) }
        w.tick(2)
        #expect(w.phases[0] == .question && w.errands[0].note == "La frenaste" && w.phases[1] != .waiting)
    }

    @Test("Con algo a medio escribir no le pide que siga: queda para vos")
    func halfWritten() async throws {
        let w = try await NightWorld([.claude])
        w.store.beginNight()
        try await w.opens(0)
        w.event(try w.session(0), "StopFailure", ["error": "overloaded"])
        let rt = try w.runtime(0)
        guard rt.mayPass else { return #expect(Bool(false), "\(rt.status)") }
        rt.terminal?.sendInput(Array("esperá que".utf8)[...])
        w.tick(310)
        #expect(w.phases == [.question] && w.errands[0].note?.contains("a medio escribir") == true)
    }

    @Test("Si se cortó por un error y se cerró, al reabrirla sigue: no figura lista")
    func closesWhileRetrying() async throws {
        let w = try await NightWorld([.claude])
        w.store.beginNight()
        try await w.opens(0)
        let session = try w.session(0), rt = try w.runtime(0)
        w.world.dir.write("claude/projects/tienda/\(try #require(session.agentSessionId)).jsonl", "{}\n")
        w.event(session, "StopFailure", ["error": "overloaded"])
        w.tick()
        #expect(w.phases == [.retrying])
        w.store.processExited(session.id, terminal: try #require(rt.terminal), code: 1)
        w.tick(200)
        #expect(w.phases == [.retrying] && w.world.processes.launches.count == 1)
        w.tick(110)
        #expect(w.world.processes.launches.count == 2 && w.world.processes.launches.last?.args.last == InterruptedWork.prompt)
        #expect(w.phases == [.working])
    }

    @Test("La IA le cambia el nombre a su rama: la tarea la sigue encontrando")
    func renamedBranch() async throws {
        let w = try await NightWorld([.claude])
        w.store.beginNight()
        try await w.opens(0)
        let folder = try #require(w.store.errandBranch(w.errands[0])?.worktreePath)
        #expect(w.repo.sh("git -C '\(folder)' branch -m otro-nombre").status == 0)
        await w.store.refreshGitNow()
        #expect(w.store.errandBranch(w.errands[0])?.worktreePath == folder)
        try "x\n".write(toFile: folder + "/x.txt", atomically: true, encoding: .utf8)
        try w.finish(0)
        w.tick()
        #expect(await waitUntil { w.errands[0].changes?.files == 1 })
    }

    @Test("Quitás la rama mientras se prepara: se saltea y sigue con la próxima")
    func removedWhilePreparing() async throws {
        let w = try await NightWorld([.claude, .claude], files: ["package.json": "{}", "package-lock.json": "{}"])
        w.store.beginNight()
        #expect(await waitUntil { w.store.tick(); return w.store.errandBranch(w.errands[0]) != nil && w.store.errandBranches.isEmpty })
        let branch = try #require(w.store.errandBranch(w.errands[0]))
        #expect(await w.store.performRemove(.branch(branch.id)))
        #expect(await waitUntil { w.store.tick(); return w.phases[0] == .failed })
        #expect(w.phases[1] == .preparing)
    }

    @Test("Avisa cuando corresponde: pausado, o si la seguís usando, como cualquier sesión")
    func notices() async throws {
        let w = try await NightWorld([.claude, .claude])
        w.store.beginNight()
        try await w.opens(0)
        try w.finish(0)
        try await w.opens(1)
        #expect(w.world.notifier.posts.isEmpty)
        // La primera ya está: le pedís algo más.
        w.event(try w.session(0), "UserPromptSubmit", ["prompt": "Y el título"])
        try w.finish(0, "Título cambiado.")
        #expect(w.world.notifier.posts.map(\.body) == ["Título cambiado."])
        w.store.pauseNight()
        w.event(try w.session(1), "PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "ls"]])
        #expect(w.world.notifier.posts.count == 2)
        w.event(try w.session(1), "PostToolUse", ["tool_name": "Bash", "tool_input": ["command": "ls"]])
        try w.finish(1, "Terminé.")
        #expect(w.world.notifier.posts.last?.body == "Terminé.")
    }

    @Test("Frenar una sigue con la próxima, y una que ya empezó no se cambia en silencio")
    func stopOne() async throws {
        let w = try await NightWorld([.claude, .claude])
        w.store.beginNight()
        try await w.opens(0)
        var edited = w.errands[0]
        edited.start.prompt = "Otra cosa"
        #expect(!w.store.updateErrand(edited) && w.store.updateErrand(w.errands[1]))
        let id = try w.session(0).id
        w.store.stopErrand(w.errands[0].id)
        #expect(w.phases[0] == .failed && w.errands[0].note == "La frenaste" && w.store.sessionContext(id) != nil)
        try await w.opens(1)
        #expect(w.phases[1] == .working)
        w.store.stopErrand(w.errands[0].id)
        #expect(w.phases[0] == .failed)
    }

    @Test("Frenar una mientras se crea su rama: la próxima espera a que git termine")
    func stopWhileBranching() async throws {
        let w = try await NightWorld([.claude, .claude])
        w.store.beginNight()
        #expect(w.phases == [.preparing, .waiting] && w.store.errandBranches.count == 1)
        w.store.stopErrand(w.errands[0].id)
        w.tick(3)
        #expect(w.phases == [.failed, .waiting])
        try await w.opens(1)
        #expect(w.phases == [.failed, .working] && w.world.processes.launches.count == 1)
    }

    @Test("El proyecto cambia de id al juntarse con el de la cuenta: sus tareas y carreras lo siguen")
    func rekeyed() async throws {
        let w = try await NightWorld([.claude])
        let race = Race(projectId: w.projectId, prompt: "Algo", runners: [(.claude, nil), (.codex, nil)], permissions: .auto)
        w.store.races = [race]
        let old = try #require(w.store.project(w.projectId))
        var new = Project(id: UUID(), name: old.name, path: old.path)
        new.branches = old.branches
        w.store.rekeyProject(from: old, to: new)
        #expect(w.errands.map(\.projectId) == [new.id] && w.store.races[0].projectId == new.id)
        #expect(w.store.races[0].entries.allSatisfy { $0.projectId == new.id })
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
