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
    func reopen(leaving: AppStore.Leaving = .everything, crashing: Bool = false) {
        if crashing {
            store.updateNotes()
            store.runtimes.values.forEach { $0.terminal?.leaveRunning() }
            store.commandRuns.forEach { $0.terminal?.leaveRunning() }
            store.isShuttingDown = true
        } else {
            store.shutdown(leaving: leaving)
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
        w.store.shutdown(leaving: .everything)
        try w.bench.touch("fin")
        #expect(await waitUntil { w.bench.running.isEmpty })
        w.reopen()
        w.store.start()
        defer { w.store.shutdown() }
        #expect(await waitUntil { w.store.runtimes[id]?.status == .exited(0) })
        #expect(w.text(id).contains("listo\nchau"))
        #expect(await waitUntil { w.bench.sessions.isEmpty })
    }

    @Test("Si terminó la tarea y después se cerró mal, la tarea no queda como a medias y la respuesta está en el historial")
    func finishedThenCrashed() async throws {
        let w = try ReopenWorld()
        let id = try w.open("echo listo; while [ ! -e $D/fin ]; do sleep 0.02; done; exit 9")
        #expect(await w.shows("listo", id))
        let launch = try w.rt(id).launchId
        w.store.handle([HiveEvent(sessionId: id, source: "claude", name: "UserPromptSubmit", payload: ["prompt": "Hacé el deploy"], launchId: launch)])
        w.store.shutdown(leaving: .everything)
        try w.hook("Stop", id, launch: launch, payload: #"{"last_assistant_message":"Quedó publicado"}"#)
        try w.bench.touch("fin")
        #expect(await waitUntil { w.bench.running.isEmpty })
        w.reopen()
        // La terminal puede contar que terminó antes de que se lean los avisos.
        #expect(await waitUntil { w.store.heldExits?.isEmpty == false })
        w.store.start()
        defer { w.store.shutdown() }
        #expect(await waitUntil { w.store.runtimes[id]?.isRunning == false && w.store.heldExits == nil })
        #expect(w.store.sessionContext(id)?.session.pendingWork == nil)
        #expect(await waitUntil { w.store.history.load(id).contains { $0.text.contains("Quedó publicado") } })
    }

    @Test("Un Codex que pasó a pedirte permiso mientras no estaba te avisa al volver")
    func blockedMeanwhile() async throws {
        let w = try ReopenWorld()
        let signal = { (state: String) in "printf '\\033]7501;app=codex:state=\(state)\\033\\\\'" }
        let id = try w.open("echo listo; \(signal("working")); while [ ! -e $D/ya ]; do sleep 0.02; done; \(signal("blocked:kind=permission")); touch $D/pidio; read x", .codex)
        #expect(await waitUntil { w.store.runtimes[id]?.turnSignal == .working })
        #expect(try w.rt(id).status == .working)
        w.store.shutdown(leaving: .everything)
        try w.bench.touch("ya")
        #expect(await waitUntil { FileManager.default.fileExists(atPath: w.bench.dir.appendingPathComponent("pidio").path) })
        w.reopen()
        #expect(await waitUntil { w.store.runtimes[id]?.status == .attention })
        #expect(try w.rt(id).unseen && w.world.notifier.posts.count == 1)
        // Si se cierra y se abre de nuevo, ya lo sabe: no avisa otra vez.
        w.reopen()
        #expect(await waitUntil { w.store.runtimes[id]?.terminal?.isReturning == false })
        #expect(try w.rt(id).status == .attention && w.world.notifier.posts.count == 1)
    }

    @Test("Un guardián que tarda en contestar no hace que la misma conversación arranque dos veces")
    func slowGuardian() async throws {
        let w = try ReopenWorld()
        let id = try w.open("echo listo; read x")
        #expect(await w.shows("listo", id))
        let launch = try w.rt(id).launchId
        w.store.shutdown(leaving: .everything)
        try w.hook("Stop", id, launch: launch, payload: #"{"last_assistant_message":"Quedó"}"#)
        w.bench.silence.isOn = true
        w.reopen()
        w.store.start()
        defer { w.store.shutdown() }
        w.store.activate(id)
        #expect(try w.rt(id).isLaunching && w.processes.launches == 1)
        w.bench.silence.isOn = false
        #expect(await w.shows("listo", id))
        #expect(await waitUntil { w.store.runtimes[id]?.isLaunching == false && w.store.awaitingGuardian.isEmpty })
        #expect(try w.rt(id).isRunning && w.rt(id).launchId == launch && w.processes.launches == 1)
        // Lo que avisó mientras no se sabía de quién era no se tiró.
        #expect(await waitUntil { w.store.runtimes[id]?.status == .waiting })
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
        w.store.start()
        defer { w.store.shutdown() }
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

    @Test("Un script que volvió se puede repetir con las mismas variables")
    func scriptKeepsItsVariables() async throws {
        let w = try ReopenWorld()
        let project = try #require(w.store.scratchProject), branch = try w.scratch
        let id = try #require(w.store.runScript(name: "Preparar", command: "echo \"raíz=$HIVE_ROOT_PATH.\"; while [ ! -e \(w.bench.dir.path)/fin ]; do sleep 0.02; done; exit 1", projectId: project.id,
                                                branchId: branch.id, environment: ["HIVE_ROOT_PATH": "/mi/proyecto"]))
        #expect(await waitUntil { w.store.commandRuns.first { $0.id == id }?.terminal?.fullText().contains("raíz=/mi/proyecto.") == true })
        w.reopen()
        let run = try #require(w.store.commandRuns.first)
        try w.bench.touch("fin")
        #expect(await waitUntil { !run.running })
        w.store.restartRun(run.id)
        #expect(await waitUntil { !run.running && run.terminal?.fullText().contains("raíz=/mi/proyecto.") == true })
    }

    @Test("Cortar todo al salir no deja nada corriendo")
    func quitCutsEverything() async throws {
        let w = try ReopenWorld()
        let id = try w.open("trap 'sleep 0.6; echo guardé > $D/guardado; exit 0' TERM; echo listo; while :; do sleep 0.02; done")
        #expect(await w.shows("listo", id))
        let pid = try #require(w.bench.running.first?.pid)
        w.reopen(leaving: .nothing)
        // Abrirla enseguida espera a que la de antes termine de guardar: dos con la misma conversación se pisan.
        #expect(try w.rt(id).status == .dormant)
        w.store.activate(id)
        #expect(try w.rt(id).isLaunching && w.processes.launches == 1 && kill(pid, 0) == 0)
        #expect(await waitUntil { w.processes.launches == 2 })
        #expect(kill(pid, 0) != 0 && FileManager.default.fileExists(atPath: w.bench.dir.appendingPathComponent("guardado").path))
        #expect(await w.shows("listo", id))
        w.store.shutdown()
        #expect(await waitUntil { w.bench.sessions.isEmpty })
    }

    /// Una sesión que trabaja y otra que espera, las dos a cargo del guardián.
    private func busyAndIdle(_ w: ReopenWorld) async throws -> (busy: UUID, idle: UUID) {
        let ids = (try w.open("echo listo; read x"), try w.open("echo listo; read x"))
        #expect(await w.shows("listo", ids.0))
        #expect(await w.shows("listo", ids.1))
        w.store.handle([HiveEvent(sessionId: ids.0, source: "claude", name: "UserPromptSubmit", payload: ["prompt": "Hacé el deploy"], launchId: try w.rt(ids.0).launchId)])
        #expect(try w.rt(ids.0).status == .working)
        return ids
    }

    private func quit(_ w: ReopenWorld, restart: UpdateRestart? = nil, reopens: Bool = false, loggingOut: Bool = false,
                      leave: @escaping (String, RestartSummary) -> QuitChoice? = { _, _ in Issue.record("no tenía que preguntar"); return nil },
                      confirm: @escaping (String) -> Bool = { _ in Issue.record("no tenía que preguntar"); return false }) -> Bool {
        HiveAppDelegate.terminateReply(store: w.store, restart: restart, reopens: reopens, isLoggingOut: loggingOut, leave: leave) { message, _ in confirm(message) } == .terminateNow
    }

    @Test("Actualizar no corta nada, tampoco lo que dejaste escrito en una terminal", arguments: [UpdateRestart.now, .whenCalm, nil])
    func restartCutsNothing(restart: UpdateRestart?) async throws {
        let w = try ReopenWorld()
        let ids = try await busyAndIdle(w)
        try w.rt(ids.idle).draft.type(Array("hola che".utf8)[...])
        let name = try #require(w.store.sessionContext(ids.busy)?.session.name)
        #expect(w.store.restartSummary() == RestartSummary(continuing: [name]) && !w.store.isBusyForRestart)
        #expect(w.store.restartSummary().lines.map(\.text) == ["Sigue trabajando mientras tanto: «\(name)»."])
        if restart == .now {
            let popover = UpdateReadyPopover(version: "0.4.0", updates: AppUpdates()) {}.environment(w.store)
            let reps = await Snapshot.render(popover, size: CGSize(width: 300, height: 260), name: "version-lista-sin-cortar", defaults: .standard)
            #expect(reps.allSatisfy { Snapshot.distinctColors($0) > 3 })
        }
        // Desde el menú tampoco hay nada que avisar.
        #expect(quit(w, restart: restart, reopens: restart == nil))
        w.reopen()
        #expect(w.bench.running.count == 2)
        #expect(try w.rt(ids.busy).status == .working && w.rt(ids.idle).draft.hasText && w.rt(ids.idle).isRunning)
        w.store.shutdown()
    }

    @Test("Con ⌘Q elegís: dejarlos trabajando deja solo lo que está haciendo algo")
    func quitLeavingThem() async throws {
        let w = try ReopenWorld()
        let ids = try await busyAndIdle(w)
        var asked: [String] = []
        var detail = ""
        let left = quit(w, leave: { message, summary in
            asked.append(message)
            detail = QuitWarning.leavingDetail(summary)
            return nil
        })
        #expect(!left && detail == "Si los dejás, siguen sin Havebee: quedan a la vista en la barra de menú y siguen gastando tu límite de uso.")
        #expect(asked == ["Hay una sesión trabajando"] && w.bench.running.count == 2)
        // Lo que le estabas escribiendo a la que trabaja se pierde solo si la cortás.
        try w.rt(ids.busy).draft.type(Array("hola che".utf8)[...])
        _ = quit(w, leave: { _, summary in
            detail = QuitWarning.leavingDetail(summary)
            return nil
        })
        let busyName = try #require(w.store.sessionContext(ids.busy)?.session.name)
        #expect(detail.hasSuffix("\n\nSi cortás todo, se pierde además lo que escribiste sin mandar en «\(busyName)».") && !detail.contains("Se pierde lo que"), "\(detail)")
        try w.rt(ids.busy).draft = PromptDraft()
        let launch = try w.rt(ids.busy).launchId, name = try #require(w.store.sessionContext(ids.busy)?.session.name)
        #expect(quit(w, leave: { _, _ in .leave }))
        #expect(await waitUntil { w.bench.running.count == 1 })
        // Lo que muestra el ícono mientras tanto.
        let watch = GuardedWatch(trust: w.bench.access.trust, running: w.bench.access.running, events: w.world.paths.eventsDir)
        #expect(watch.works() == [GuardedWork(id: launch, name: name, state: .working)])
        try w.hook("PermissionRequest", ids.busy, launch: launch, payload: #"{"tool_name":"Bash","tool_input":{"command":"ls"}}"#)
        #expect(watch.works()?.first?.state == .waiting)
        w.reopen()
        #expect(try w.rt(ids.busy).status == .working && w.rt(ids.idle).status == .dormant)
        #expect(quit(w, leave: { _, _ in .cut }))
        #expect(await waitUntil { w.bench.running.isEmpty })
    }

    @Test("Lo que elegiste recordar no se pregunta más, salvo que se pierda algo")
    func quitRemembered() async throws {
        let w = try ReopenWorld()
        let ids = try await busyAndIdle(w)
        w.world.quitChoice = .leave
        try w.rt(ids.idle).draft.type(Array("hola che".utf8)[...])
        var asked: [String] = []
        let left = quit(w, confirm: { asked.append($0); return false })
        #expect(!left && asked == ["Hay un texto sin mandar"] && w.bench.running.count == 2)
        try w.rt(ids.idle).draft = PromptDraft()
        #expect(quit(w))
        #expect(await waitUntil { w.bench.running.count == 1 })
        w.world.quitChoice = .cut
        w.reopen()
        // Que se corte lo que trabaja ya lo elegiste, pero no perder lo que le estabas escribiendo.
        try w.rt(ids.busy).draft.type(Array("hola che".utf8)[...])
        asked = []
        let cut = quit(w, confirm: { asked.append($0); return false })
        #expect(!cut && asked == ["Hay una sesión trabajando y un texto sin mandar"] && w.bench.running.count == 1)
        try w.rt(ids.busy).draft = PromptDraft()
        #expect(quit(w))
        #expect(await waitUntil { w.bench.running.isEmpty })
    }

    @Test("Al salir de tu sesión de macOS se corta como siempre: no hay nada que dejar")
    func loggingOut() async throws {
        let w = try ReopenWorld()
        _ = try await busyAndIdle(w)
        var asked: [String] = []
        let left = quit(w, loggingOut: true, confirm: { asked.append($0); return true })
        #expect(left && asked == ["Hay una sesión trabajando"])
        #expect(await waitUntil { w.bench.running.isEmpty })
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication), targetDescriptor: nil, returnID: 0, transactionID: 0)
        #expect(!QuitChoice.isLoggingOut(event))
        event.setAttribute(NSAppleEventDescriptor(enumCode: OSType(kAEReallyLogOut)), forKeyword: AEKeyword(kAEQuitReason))
        #expect(QuitChoice.isLoggingOut(event))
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
        w.store.shutdown(leaving: .everything)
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
        w.store.shutdown(leaving: .everything)
        let state = try Data(contentsOf: w.world.paths.stateFile)
        try Data("roto".utf8).write(to: w.world.paths.stateFile)
        w.reopen()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(w.bench.running.count == 1)
        w.store.shutdown(leaving: .everything)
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
