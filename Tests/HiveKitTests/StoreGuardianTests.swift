import AppKit
import Foundation
@testable import HiveCore
import Testing
@testable import HiveKit

/// Una Havebee que se cierra y se vuelve a abrir, con programas de verdad y un guardián que sigue.
@MainActor
private final class ReopenWorld {
    let world = TestWorld()
    let bench: GuardianBench
    let processes = ScriptedProcesses()
    private(set) var store: AppStore

    init(keeps: Bool = true) throws {
        _ = NSApplication.shared
        bench = try GuardianBench()
        world.realProcesses = processes
        world.guardian = bench.access
        world.settings.keepsAgentsRunning = keeps
        world.now = Date()
        store = world.makeStore()
    }

    var scratch: Branch { get throws { try #require(store.scratchProject?.branches.first) } }

    /// `body`: qué hace el agente. `$D` es la carpeta donde el test le deja señales.
    func open(_ body: String, _ kind: SessionKind = .claude) throws -> UUID {
        processes.agents[kind == .claude ? "claude" : "codex"] = try bench.script("agente", "D='\(bench.dir.path)'\n" + body)
        store.requestNewSession(branchId: try scratch.id, kind: kind)
        let id = try #require(try scratch.sessions.last?.id)
        store.activate(id)
        return id
    }

    func rt(_ id: UUID) throws -> SessionRuntime { try #require(store.runtimes[id]) }
    func text(_ id: UUID) -> String { store.runtimes[id]?.terminal?.fullText() ?? "" }
    func shows(_ text: String, _ id: UUID) async -> Bool {
        await waitUntil { self.store.runtimes[id]?.terminal?.isReturning == false && self.text(id).contains(text) }
    }

    /// Se cierra dejándolo todo corriendo, y se abre de nuevo.
    func reopen(leavesRunning: Bool = true, crashing: Bool = false) {
        if crashing {
            store.updateNotes()
            store.runtimes.values.forEach { $0.terminal?.leaveRunning() }
            store.commandRuns.forEach { $0.terminal?.leaveRunning() }
            store.isShuttingDown = true
        } else {
            store.shutdown(leavesRunning: leavesRunning)
        }
        store = world.makeStore()
    }

    /// Lo que contaría un hook del agente.
    func hook(_ name: String, _ id: UUID, launch: UUID, payload: String = "{}") throws {
        let event = "\(id.uuidString)\tclaude\t\(name)\t\(launch.uuidString)\n\(payload)"
        try FileManager.default.createDirectory(at: world.paths.eventsDir, withIntermediateDirectories: true)
        try event.write(to: world.paths.eventsDir.appendingPathComponent("\(UUID().uuidString).evt"), atomically: true, encoding: .utf8)
    }
}

@MainActor
@Suite("Store: las terminales siguen sin Havebee")
struct StoreGuardianTests {
    @Test("Un agente sigue trabajando mientras Havebee no está, y al volver no se relanza")
    func agentKeepsWorking() async throws {
        let w = try ReopenWorld()
        let id = try w.open("echo arrancó $HIVE_LAUNCH_ID; while [ ! -e $D/seguir ]; do sleep 0.02; done; echo siguió; read x; echo \"leí $x\"; read y")
        #expect(await w.shows("arrancó", id))
        let launch = try w.rt(id).launchId
        w.store.handle([HiveEvent(sessionId: id, source: "claude", name: "UserPromptSubmit", payload: ["prompt": "Hacé el deploy"], launchId: launch)])
        #expect(try w.rt(id).status == .working && w.store.sessionContext(id)?.session.pendingWork != nil)
        w.reopen()
        // Trabaja con Havebee cerrada.
        try w.bench.touch("seguir")
        #expect(await w.shows("siguió", id))
        let rt = try w.rt(id)
        #expect(rt.status == .working && rt.isRunning && rt.launchId == launch && w.text(id).contains(launch.uuidString))
        #expect(w.processes.launches == 1)
        // Al abrirla no se lanza otra vez.
        w.store.activate(id)
        #expect(w.processes.launches == 1 && w.store.sessionContext(id)?.session.pendingWork?.launchId == launch)
        rt.terminal?.sendInput(Array("hola\n".utf8)[...])
        #expect(await w.shows("leí hola", id))
    }

    @Test("Si el agente terminó su turno mientras no estaba, al volver te toca a vos")
    func turnEndedMeanwhile() async throws {
        let w = try ReopenWorld()
        let id = try w.open("echo listo; read x")
        #expect(await w.shows("listo", id))
        w.store.userInput(id, [13])
        let launch = try w.rt(id).launchId
        w.reopen()
        // Pidió un permiso que se resolvió, trabajó mucho y terminó. Y hay un aviso viejo de otro lanzamiento.
        try w.hook("StopFailure", id, launch: UUID())
        let bash = #"{"tool_name":"Bash","tool_input":{"command":"ls"}}"#
        try w.hook("PermissionRequest", id, launch: launch, payload: bash)
        for _ in 0..<1500 { try w.hook("PostToolUse", id, launch: launch, payload: bash) }
        try w.hook("Stop", id, launch: launch, payload: #"{"last_assistant_message":"Quedó"}"#)
        #expect(w.world.notifier.posts.isEmpty)
        let start = Date()
        w.store.start()
        defer { w.store.shutdown() }
        #expect(await waitUntil { w.store.runtimes[id]?.status == .waiting })
        #expect(Date().timeIntervalSince(start) < 10)
        #expect(try w.rt(id).unseen && w.store.sessionContext(id)?.session.pendingWork == nil && w.world.badge == "1")
        // Un solo aviso, y del final.
        #expect(w.world.notifier.posts.count == 1 && w.world.notifier.posts.first?.body.contains("Quedó") == true, "\(w.world.notifier.posts)")
        #expect(await waitUntil { (try? FileManager.default.contentsOfDirectory(atPath: w.world.paths.eventsDir.path))?.isEmpty == true })
    }

    @Test("Si se cerró mientras no estaba, cuenta cómo")
    func exitedMeanwhile() async throws {
        let w = try ReopenWorld()
        let id = try w.open("echo listo; while [ ! -e $D/fin ]; do sleep 0.02; done; echo chau; exit 0")
        #expect(await w.shows("listo", id))
        w.store.shutdown(leavesRunning: true)
        try w.bench.touch("fin")
        #expect(await waitUntil { w.bench.running.isEmpty })
        w.reopen()
        #expect(await waitUntil { w.store.runtimes[id]?.status == .exited(0) })
        #expect(w.text(id).contains("listo\nchau"))
        #expect(await waitUntil { w.bench.sessions.isEmpty })
    }

    @Test("Un pedido de permiso, lo que no viste y lo que estabas escribiendo siguen igual")
    func keepsState() async throws {
        let w = try ReopenWorld()
        let id = try w.open("echo listo; read x")
        #expect(await w.shows("listo", id))
        w.store.handle([HiveEvent(sessionId: id, source: "claude", name: "PermissionRequest", payload: ["tool_name": "Bash", "tool_input": ["command": "ls"]],
                                  launchId: try w.rt(id).launchId)])
        try w.rt(id).draft.type(Array("hola che".utf8)[...])
        let before = try w.rt(id)
        #expect(before.status == .attention && before.unseen)
        for crashing in [false, true] {
            w.reopen(crashing: crashing)
            let rt = try w.rt(id)
            #expect(rt !== before)
            #expect(rt.status == .attention)
            #expect(rt.unseen)
            #expect(rt.statusNotice == before.statusNotice)
            #expect(rt.pendingPermission == before.pendingPermission)
            #expect(rt.waitingPermissions == before.waitingPermissions)
            #expect(rt.draft == before.draft)
            #expect(rt.hooksSeen == before.hooksSeen)
            #expect(await w.shows("listo", id))
        }
    }

    @Test("Una Terminal vuelve con lo que estaba corriendo")
    func shell() async throws {
        let w = try ReopenWorld()
        w.store.requestNewSession(branchId: try w.scratch.id, kind: .shell)
        let id = try #require(try w.scratch.sessions.last?.id)
        w.store.activate(id)
        let terminal = try #require(try w.rt(id).terminal)
        #expect(await waitUntil { !w.text(id).isEmpty })
        terminal.sendInput(Array("cat\n".utf8)[...])
        #expect(await waitUntil { terminal.foregroundJob == "cat" })
        w.reopen()
        #expect(await waitUntil { w.store.runtimes[id]?.terminal?.foregroundJob == "cat" })
        #expect(try w.rt(id).status == .idle)
        try w.rt(id).terminal?.sendInput(Array("eco\n".utf8)[...])
        #expect(await waitUntil { w.text(id).components(separatedBy: "eco").count >= 3 })
        // Detenerla la cierra, aunque el shell ignore el primer aviso.
        w.store.stop(id)
        #expect(await waitUntil { w.store.runtimes[id]?.status.isExited == true && w.bench.running.isEmpty })
    }

    @Test("Un comando sigue corriendo y vuelve a su lugar")
    func command() async throws {
        let w = try ReopenWorld()
        let project = try #require(w.store.scratchProject), branch = try w.scratch
        w.store.saveCommand(projectId: project.id, commandId: nil, name: "Servidor", command: "echo escucho; while [ ! -e \(w.bench.dir.path)/fin ]; do sleep 0.02; done; echo cierro; exit 3")
        let command = try #require(w.store.scratchProject?.commands.last)
        w.store.run(command.id, projectId: project.id, branchId: branch.id)
        #expect(await waitUntil { w.store.commandRuns.first?.terminal?.fullText().contains("escucho") == true })
        let started = w.store.commandRuns.first?.startedAt
        w.reopen()
        let run = try #require(w.store.commandRuns.first)
        #expect(run.running && run.name == "Servidor" && run.commandId == command.id && w.store.runningRun(commandId: command.id, branchId: branch.id) === run)
        #expect(abs(run.startedAt.timeIntervalSince(started ?? .distantPast)) < 0.01 && w.store.dockRunId == run.id)
        try w.bench.touch("fin")
        #expect(await waitUntil { !run.running })
        #expect(run.exitCode == 3 && run.terminal?.fullText().contains("escucho\ncierro") == true)
    }

    @Test("Cortar todo al salir no deja nada corriendo")
    func quitCutsEverything() async throws {
        let w = try ReopenWorld()
        let id = try w.open("trap 'echo guardé > $D/guardado; exit 0' TERM; echo listo; while :; do sleep 0.02; done")
        #expect(await w.shows("listo", id))
        w.reopen(leavesRunning: false)
        #expect(await waitUntil { w.bench.running.isEmpty })
        #expect(FileManager.default.fileExists(atPath: w.bench.dir.appendingPathComponent("guardado").path))
    }

    @Test("Con el ajuste apagado, las terminales son de Havebee como siempre")
    func off() async throws {
        let w = try ReopenWorld(keeps: false)
        let id = try w.open("echo listo; read x")
        #expect(await w.shows("listo", id))
        #expect(w.bench.sessions.isEmpty && w.store.runtimes[id]?.terminal?.outlivesHavebee == false)
        w.reopen()
        #expect(try w.rt(id).status == .dormant)
    }

    @Test("Apagar el ajuste no abandona lo que ya estaba corriendo")
    func switchedOff() async throws {
        let w = try ReopenWorld()
        let id = try w.open("echo listo; read x")
        #expect(await w.shows("listo", id))
        w.store.shutdown(leavesRunning: true)
        w.world.settings.keepsAgentsRunning = false
        w.reopen()
        #expect(await w.shows("listo", id))
        #expect(try w.rt(id).isRunning)
    }

    @Test("Lo que ya no es de ninguna sesión se cierra; si no se pudo leer el estado, no se toca")
    func strangers() async throws {
        let w = try ReopenWorld()
        let id = try w.open("echo listo; read x")
        #expect(await w.shows("listo", id))
        w.store.shutdown(leavesRunning: true)
        let state = try Data(contentsOf: w.world.paths.stateFile)
        try Data("roto".utf8).write(to: w.world.paths.stateFile)
        w.reopen()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(w.bench.running.count == 1)
        w.store.shutdown(leavesRunning: true)
        // Alguien la borró del estado.
        var saved = try #require(try JSONSerialization.jsonObject(with: state) as? [String: Any])
        var projects = try #require(saved["projects"] as? [[String: Any]])
        for i in projects.indices {
            var branches = projects[i]["branches"] as? [[String: Any]] ?? []
            for j in branches.indices { branches[j]["sessions"] = [] as [Any] }
            projects[i]["branches"] = branches
        }
        saved["projects"] = projects
        try JSONSerialization.data(withJSONObject: saved).write(to: w.world.paths.stateFile)
        w.reopen()
        #expect(await waitUntil { w.bench.running.isEmpty })
    }

    @Test("Una nota de otra versión se entiende igual: lo que no conoce no se lleva puesto lo demás")
    func notesFromOtherVersions() throws {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        // Como la escribe esta versión: si cambia, las terminales que sigan al actualizar tienen que volver igual.
        let saved = #"{"session":{"id":"11111111-2222-3333-4444-555555555555","kind":"claude","status":{"working":{}},"unseen":true,"backgroundAgents":2,"draft":{"shape":[120,32],"inPaste":false,"isReading":false}},"screen":{"keptLines":10010,"clears":[{"offset":7,"date":1000}]}}"#
        let note = try #require(TerminalNote(Data(saved.utf8)))
        #expect(note.session?.id == id && note.session?.status == .working && note.session?.unseen == true && note.session?.backgroundAgents == 2 && note.session?.draft != PromptDraft())
        #expect(note.screen.keptLines == 10010 && note.screen.clears.first?.offset == 7)
        let newer = #"{"session":{"id":"11111111-2222-3333-4444-555555555555","kind":"claude","status":{"pensando":{}},"pause":"mañana","unseen":true,"algo":1},"screen":"otra cosa"}"#
        let lenient = try #require(TerminalNote(Data(newer.utf8)))
        #expect(lenient.session?.id == id && lenient.session?.status == .idle && lenient.session?.unseen == true && lenient.screen == TerminalScreen())
        #expect(TerminalNote(nil) == nil && TerminalNote(Data("no".utf8)) == nil)
        var full = TerminalNote.SessionPart(id: id, kind: .codex)
        full.status = .crashed(3)
        full.turnSignal = .blocked
        full.waitingPermissions = [WaitingPermission(key: PermissionRequestKey(toolName: "Bash", input: nil), notice: "x")]
        #expect(TerminalNote(TerminalNote(session: full).data)?.session == full)
    }
}
