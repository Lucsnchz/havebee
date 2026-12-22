import AppKit
import Foundation
import HiveCore
import Testing
@testable import HiveKit

/// Una sesión de «Terminales» creada con un pedido.
@MainActor
private struct StartFixture {
    nonisolated static let prompt = "Revisá el checkout\ny los cupones"
    let world = TestWorld()
    let store: AppStore
    let id: UUID

    init(_ kind: SessionKind = .claude, start: SessionStart = SessionStart(prompt: prompt), installed: Bool = true) throws {
        if !installed { world.processes.installed = [] }
        store = world.makeStore()
        let branch = try #require(store.scratchProject?.branches.first)
        store.requestNewSession(branchId: branch.id, kind: kind, start: start)
        id = try #require(store.scratchProject?.allSessions.last?.id)
        store.activate(id)
    }

    var session: Session { get throws { try #require(store.sessionContext(id)?.session) } }
    var runtime: SessionRuntime { get throws { try #require(store.runtimes[id]) } }
    /// Cuántas veces salió el pedido, sumando todos los lanzamientos.
    var sent: Int { world.processes.launches.flatMap(\.args).filter { $0 == Self.prompt }.count }

    func event(_ source: String, _ name: String, _ payload: JSONValue) throws {
        store.handle([HiveEvent(sessionId: id, source: source, name: name, payload: payload, launchId: try runtime.launchId)])
    }

    func exit(code: Int32?) throws {
        store.processExited(id, terminal: try #require(try runtime.terminal), code: code)
    }
}

@MainActor
@Suite("Store: sesión nueva con un pedido")
struct StoreSessionStartTests {
    @Test("Arranca trabajando, con el nombre del pedido, y lo olvida cuando el agente confirma que lo recibió")
    func claude() throws {
        let f = try StartFixture(start: SessionStart(prompt: StartFixture.prompt, model: "opus", permissions: .edits))
        let launch = try #require(f.world.processes.launches.last)
        #expect(launch.args.suffix(2) == ["--", StartFixture.prompt])
        #expect(launch.args.contains("acceptEdits"))
        #expect(try f.runtime.status == .working && f.session.name == "Revisá el checkout")
        // Todavía no confirmó: queda anotado que salió, por si se corta.
        #expect(try f.session.start?.promptSent == true && f.session.start?.prompt == StartFixture.prompt)
        #expect(try f.session.pendingWork == nil)

        try f.event("claude", "UserPromptSubmit", ["prompt": .string(StartFixture.prompt)])
        #expect(try f.session.start == SessionStart(model: "opus", permissions: .edits))
        #expect(try f.session.pendingWork != nil && f.session.recoveredDraft == nil)
        #expect(f.store.restartSummary() == RestartSummary(resuming: [try f.session.name]))

        f.store.relaunch(f.id)
        #expect(f.world.processes.launches.count == 2 && f.sent == 1)
        #expect(try f.session.recoveredDraft == nil)
    }

    @Test("Al retomar valen los permisos que dejaste adentro de la sesión, no los que elegiste al crearla")
    func changedPermissions() throws {
        let f = try StartFixture(start: SessionStart(prompt: StartFixture.prompt, permissions: .ask))
        try f.event("claude", "UserPromptSubmit", ["prompt": .string(StartFixture.prompt), "permission_mode": "default"])
        #expect(try f.session.start == SessionStart(permissions: .ask))
        try f.event("claude", "PreToolUse", ["tool_name": "Bash", "permission_mode": "plan", "agent_id": "a1"])
        #expect(try f.session.start?.permissions == .ask)
        // ⇧Tab: ya no hay que forzar que pregunte.
        try f.event("claude", "PreToolUse", ["tool_name": "Edit", "permission_mode": "acceptEdits"])
        #expect(try f.session.start?.permissions == .edits)
        try f.event("claude", "PostToolUse", ["tool_name": "Edit", "permission_mode": "default"])
        #expect(try f.session.start?.permissions == .ask)
        // Una sesión «Como siempre» no guarda nada, y una segunda opinión sigue en solo lectura.
        let usual = try StartFixture()
        try usual.event("claude", "UserPromptSubmit", ["prompt": .string(StartFixture.prompt), "permission_mode": "acceptEdits"])
        #expect(try usual.session.start == nil)
        let opinion = try StartFixture(start: SessionStart(prompt: StartFixture.prompt, permissions: .readOnly, secondOpinionOf: UUID()))
        try opinion.event("claude", "PreToolUse", ["tool_name": "Bash", "permission_mode": "acceptEdits"])
        #expect(try opinion.session.start?.permissions == .readOnly)
    }

    @Test("Codex: lo confirma su señal de trabajo, no la de que abrió ni lo que pregunta al arrancar")
    func codex() throws {
        let f = try StartFixture(.codex)
        let terminal = try #require(try f.runtime.terminal)
        #expect(try f.runtime.status == .working)
        f.store.handle(AgentSignal(app: "codex", state: .blocked, need: .question, isStartup: true), from: terminal, session: f.id)
        #expect(try f.runtime.status == .attention && f.session.start?.promptSent == true)
        f.store.handle(AgentSignal(app: "codex", state: .idle, isStartup: true), from: terminal, session: f.id)
        f.store.handle(AgentSignal(app: "codex", state: .idle), from: terminal, session: f.id)
        #expect(try f.session.start?.promptSent == true)
        f.store.handle(AgentSignal(app: "codex", state: .working), from: terminal, session: f.id)
        #expect(try f.runtime.status == .working && f.session.start == nil && f.session.pendingWork != nil)
    }

    @Test("Codex sin la señal (una versión vieja): lo confirma el aviso de fin de turno")
    func codexNotify() throws {
        let f = try StartFixture(.codex)
        try f.event("codex", "notify", ["type": "agent-turn-complete", "thread-id": "t-1", "input-messages": [.string(StartFixture.prompt)],
                                        "last-assistant-message": "Listo"])
        #expect(try f.session.start == nil && f.runtime.status == .waiting)
    }

    @Test("Si nadie lo confirmó y quedó en silencio, avisa que no empezó; si lo primero que se sabe es que terminó, también avisa",
          arguments: [SessionKind.claude, .codex, .grok])
    func stalled(kind: SessionKind) throws {
        let f = try StartFixture(kind)
        f.store.select(nil)
        let rt = try f.runtime
        for _ in 0..<8 { f.world.advance(1); f.store.tick() }
        #expect(rt.status == .waiting && rt.unseen && rt.notice == "Todavía no empezó con tu pedido: fijate qué pregunta")
        #expect(f.world.notifier.posts.count == 1)
        // Sigue sin confirmar: si se corta, vuelve como borrador.
        #expect(try f.session.start?.promptSent == true)
        switch kind {
        case .claude: try f.event("claude", "Stop", ["last_assistant_message": "Listo"])
        case .grok: try f.event("grok", "Stop", ["last_assistant_message": "Listo"])
        // Una versión que no manda la señal.
        default: try f.event("codex", "notify", ["type": "agent-turn-complete", "thread-id": "t-1", "input-messages": [.string(StartFixture.prompt)],
                                                 "last-assistant-message": "Listo"])
        }
        #expect(rt.status == .waiting && rt.unseen && rt.notice == nil)
        let post = try #require(f.world.notifier.posts.last)
        #expect(f.world.notifier.posts.count == 2 && post.body == "Listo" && post.kind == .turn)
    }

    @Test("Si tardó en arrancar y recién ahí pregunta, también avisa que no empezó, y desde ese aviso no se responde",
          arguments: [SessionKind.claude, .grok])
    func slowStart(kind: SessionKind) throws {
        let f = try StartFixture(kind)
        f.store.select(nil)
        let rt = try f.runtime
        f.world.advance(5)
        rt.lastOutput = f.world.now
        for _ in 0..<8 { f.world.advance(1); f.store.tick() }
        #expect(rt.status == .waiting && rt.unseen && rt.notice == "Todavía no empezó con tu pedido: fijate qué pregunta")
        let post = try #require(f.world.notifier.posts.last)
        #expect(f.world.notifier.posts.count == 1 && post.body == rt.notice && post.kind == .info)
    }

    @Test("Esc para rechazar lo que pregunta al arrancar no frena el pedido: si igual lo recibe, queda pendiente y se retoma",
          arguments: [1, 8])
    func escapeAtStart(seconds: Int) throws {
        let f = try StartFixture()
        let rt = try f.runtime
        // A los 8 s ya figura «Todavía no empezó con tu pedido».
        for _ in 0..<seconds { f.world.advance(1); f.store.tick() }
        f.store.userInput(f.id, [0x1B][...])
        #expect(rt.status == .waiting && rt.notice == nil)
        #expect(try f.session.start?.promptSent == true && f.session.pendingWork == nil)
        try f.event("claude", "UserPromptSubmit", ["prompt": .string(StartFixture.prompt)])
        #expect(try rt.status == .working && f.session.pendingWork != nil)
        #expect(f.store.restartSummary() == RestartSummary(resuming: [try f.session.name]))
        // Uno de ahora sí lo frena.
        f.store.userInput(f.id, [0x1B][...])
        #expect(try rt.status == .waiting && f.session.pendingWork == nil)
    }

    @Test("Un Codex que no avisa nada y estuvo un rato imprimiendo pudo haber hecho el pedido: el aviso no dice que no empezó")
    func silentAgent() throws {
        let f = try StartFixture(.codex)
        f.store.select(nil)
        let rt = try f.runtime
        f.world.advance(10)
        rt.lastOutput = f.world.now
        for _ in 0..<8 { f.world.advance(1); f.store.tick() }
        #expect(rt.status == .waiting && rt.notice == nil)
        #expect(f.world.notifier.posts.map(\.body) == ["Espera tu respuesta."])
    }

    @Test("Si se cierra antes de confirmarlo, el pedido queda como borrador y no se manda de nuevo")
    func unconfirmed() throws {
        for kind in [SessionKind.claude, .codex, .grok] {
            let f = try StartFixture(kind)
            try f.exit(code: 1)
            #expect(try f.session.recoveredDraft == StartFixture.prompt && f.session.start == nil)
            f.store.relaunch(f.id)
            #expect(try f.runtime.status == .idle)
            #expect(f.world.processes.launches.count == 2 && f.sent == 1)
        }
    }

    @Test("Si Havebee se cierra antes de la confirmación, al reabrir queda como borrador")
    func reopened() throws {
        let f = try StartFixture()
        // El reinicio no promete retomarla.
        let name = try f.session.name
        #expect(f.store.restartSummary() == RestartSummary(cut: [name]))
        f.store.shutdown()
        let reopened = f.world.makeStore()
        reopened.activate(f.id)
        let session = try #require(reopened.sessionContext(f.id)?.session)
        #expect(session.recoveredDraft == StartFixture.prompt && session.start == nil)
        #expect(f.world.processes.launches.count == 2 && f.sent == 1)
    }

    @Test("Creada y sin abrir, el pedido sobrevive a reabrir la app y sale al lanzarla")
    func survivesReopening() throws {
        let world = TestWorld()
        let store = world.makeStore()
        let branch = try #require(store.scratchProject?.branches.first)
        store.requestNewSession(branchId: branch.id, kind: .claude, start: SessionStart(prompt: StartFixture.prompt))
        let id = try #require(store.scratchProject?.allSessions.last?.id)
        store.saveNow()
        store.shutdown()
        // Sin mandar, ni el nombre lo cuenta: el nombre sí viaja a la cuenta.
        #expect(world.processes.launches.isEmpty && store.sessionContext(id)?.session.name == "Claude 1")
        let reopened = world.makeStore()
        reopened.activate(id)
        #expect(world.processes.launches.last?.args.suffix(2) == ["--", StartFixture.prompt])
        #expect(reopened.sessionContext(id)?.session.name == "Revisá el checkout")
    }

    @Test("Con el agente sin instalar no se pierde: sale al reintentar")
    func notInstalled() throws {
        let f = try StartFixture(installed: false)
        #expect(f.world.processes.launches.isEmpty)
        #expect(try f.session.start == SessionStart(prompt: StartFixture.prompt) && f.runtime.status == .exited(nil))
        f.world.processes.installed = ["claude"]
        f.store.relaunch(f.id)
        #expect(f.sent == 1)
        #expect(try f.runtime.status == .working)
    }

    @Test("Si la pasás a otra IA antes de que salga, el pedido va con ella; el modelo no")
    func switchBeforeSending() async throws {
        let f = try StartFixture(start: SessionStart(prompt: StartFixture.prompt, model: "opus", permissions: .readOnly), installed: false)
        f.world.processes.installed = ["codex"]
        f.store.requestSwitchAgent(f.id, to: .codex)
        try #require(await waitUntil { !f.world.processes.launches.isEmpty })
        let launch = try #require(f.world.processes.launches.last)
        #expect(launch.executable == "/fake/bin/codex" && launch.args.suffix(2) == ["--", StartFixture.prompt])
        #expect(!launch.args.contains("opus") && launch.args.contains("read-only"))
    }

    @Test("Una terminal o Gemini no guardan un pedido que no pueden recibir")
    func unsupported() throws {
        for kind in [SessionKind.shell, .gemini] {
            let f = try StartFixture(kind)
            #expect(try f.session.start == nil && f.runtime.status == .idle)
            #expect(f.sent == 0)
        }
    }

    @Test("Rama inactiva: el pedido pasa por el checkout; si lo cancelás, la hoja vuelve con lo escrito")
    func checkout() async throws {
        let world = TestWorld()
        let repo = GitRepo()
        let store = world.makeStore()
        await store.addProject(at: repo.path)
        let project = try #require(store.repoProjects.first)
        #expect(await store.createBranch(NewBranchRequest(projectId: project.id, name: "fix", isNew: true, mode: .main)) == nil)
        let fix = try #require(store.project(project.id)?.branches.first { $0.name == "fix" })
        let start = SessionStart(prompt: StartFixture.prompt, effort: "high")
        store.requestNewSession(branchId: fix.id, kind: .codex, start: start)
        #expect(store.pendingCheckout?.after == .createSession(.codex, start))
        store.pendingCheckout = nil

        store.openNewSession(branchId: project.branches[0].id, kind: .claude)
        #expect(store.newSessionTarget?.start == SessionStart() && store.newSessionTarget?.kind == .claude)
        store.openNewSession(branchId: fix.id, kind: .claude)
        #expect(store.newSessionTarget?.start == start && store.newSessionTarget?.kind == .codex)
        store.newSessionTarget = nil

        store.requestNewSession(branchId: fix.id, kind: .codex, start: start)
        #expect(await store.performCheckout(try #require(store.pendingCheckout)))
        let session = try #require(store.branchContext(fix.id)?.branch.sessions.first)
        #expect(session.start == start)
        store.activate(session.id)
        #expect(world.processes.launches.last?.args.suffix(2) == ["--", StartFixture.prompt])
        // Ya se creó: la próxima vez la hoja empieza vacía.
        store.openNewSession(branchId: fix.id, kind: .gemini)
        #expect(store.newSessionTarget?.start == SessionStart() && store.newSessionTarget?.kind == .claude)
    }

    @Test("El pedido de un checkout cancelado avisa que quedó guardado y espera, aunque crees otras sesiones o canceles otro")
    func heldPrompts() async throws {
        let world = TestWorld(), repo = GitRepo()
        let store = world.makeStore()
        await store.addProject(at: repo.path)
        let project = try #require(store.repoProjects.first)
        let start = SessionStart(prompt: "Un pedido largo")
        // Desde «Nueva rama», en la carpeta principal: hay que confirmar el checkout.
        for name in ["fix", "envios"] {
            #expect(await store.createBranch(NewBranchRequest(projectId: project.id, name: name, isNew: true, mode: .main, firstSession: .claude,
                                                              firstStart: start)) == nil)
            store.cancelCheckout(try #require(store.pendingCheckout))
            #expect(store.pendingCheckout == nil)
            #expect(store.undoAction?.message == "Guardé tu pedido: está en «Nueva sesión con un pedido…» de «\(name)»")
        }
        func branch(_ name: String) throws -> UUID { try #require(store.project(project.id)?.branches.first { $0.name == name }?.id) }
        store.requestNewSession(branchId: project.branches[0].id, kind: .codex)
        store.requestNewSession(branchId: project.branches[0].id, kind: .claude, start: SessionStart(prompt: "Otra cosa"))
        for name in ["fix", "envios"] {
            store.openNewSession(branchId: try branch(name), kind: .codex)
            #expect(store.newSessionTarget?.start == start && store.newSessionTarget?.kind == .claude)
        }

        // Al crearla desde la hoja vale lo que dice la hoja, aunque lo hayas cambiado.
        #expect(repo.sh("git switch -q envios").ok)
        await store.refreshGitNow()
        store.createSession(from: try #require(store.newSessionTarget), kind: .codex, start: SessionStart(prompt: "Mejor así"))
        #expect(store.branchContext(try branch("envios"))?.branch.sessions.map(\.start) == [SessionStart(prompt: "Mejor así")])
        store.openNewSession(branchId: try branch("envios"), kind: .codex)
        #expect(store.newSessionTarget?.start == SessionStart())
        store.openNewSession(branchId: try branch("fix"), kind: .codex)
        #expect(store.newSessionTarget?.start == start)
    }

    @Test("Un pedido que espera un checkout cuenta como texto sin mandar, hasta que lo usás, lo borrás o quitás la rama")
    func heldPromptIsUnsent() async throws {
        let world = TestWorld(), repo = GitRepo()
        let store = world.makeStore()
        await store.addProject(at: repo.path)
        let project = try #require(store.repoProjects.first)
        for name in ["fix", "envios"] {
            #expect(await store.createBranch(NewBranchRequest(projectId: project.id, name: name, isNew: true, mode: .main, firstSession: .claude,
                                                              firstStart: SessionStart(prompt: "Un pedido largo"))) == nil)
            store.cancelCheckout(try #require(store.pendingCheckout))
        }
        func branch(_ name: String) throws -> UUID { try #require(store.project(project.id)?.branches.first { $0.name == name }?.id) }
        // Sin pedido no hay nada que perder.
        store.requestNewSession(branchId: try branch("fix"), kind: .claude, start: SessionStart(model: "opus"))
        store.cancelCheckout(try #require(store.pendingCheckout))
        #expect(store.restartSummary() == RestartSummary(unsent: ["el pedido para la rama envios"]))
        #expect(store.isBusyForRestart)
        #expect(HiveAppDelegate.terminateReply(store: store, restart: .whenCalm) { _ in true } == .terminateCancel)

        // Cancelar la hoja no lo pierde. Si le borraste el texto, ya no lo querés.
        store.openNewSession(branchId: try branch("envios"), kind: .claude)
        let target = try #require(store.newSessionTarget)
        store.newSessionTarget = nil
        store.cancelSession(from: target, start: target.start)
        #expect(store.restartSummary().unsent == ["el pedido para la rama envios"])
        store.cancelSession(from: target, start: SessionStart(prompt: "  \n"))
        #expect(store.restartSummary() == RestartSummary() && !store.isBusyForRestart)

        store.requestNewSession(branchId: try branch("envios"), kind: .claude, start: SessionStart(prompt: "Otro"))
        store.cancelCheckout(try #require(store.pendingCheckout))
        #expect(store.isBusyForRestart)
        // A una rama que ya no está en la barra no se puede volver.
        #expect(await store.performRemove(.branch(try branch("envios"))))
        #expect(store.restartSummary() == RestartSummary() && !store.isBusyForRestart)
    }

    @Test("Si git no puede hacer el checkout, el aviso dice dónde quedó el pedido")
    func failedCheckout() async throws {
        let world = TestWorld(), repo = GitRepo()
        let store = world.makeStore()
        await store.addProject(at: repo.path)
        let project = try #require(store.repoProjects.first)
        #expect(await store.createBranch(NewBranchRequest(projectId: project.id, name: "fix", isNew: true, mode: .main)) == nil)
        let fix = try #require(store.project(project.id)?.branches.first { $0.name == "fix" }?.id)
        #expect(repo.sh("git branch -D fix").ok)
        store.requestNewSession(branchId: fix, kind: .claude, start: SessionStart(prompt: "Un pedido largo"))
        #expect(await store.performCheckout(try #require(store.pendingCheckout)) == false)
        #expect(store.alert?.message.hasSuffix("Guardé tu pedido: está en «Nueva sesión con un pedido…» de «fix».") == true)
        store.alert = nil
        store.requestCheckout(branchId: fix)
        #expect(await store.performCheckout(try #require(store.pendingCheckout)) == false)
        #expect(store.alert?.message.contains("Guardé") == false)
    }

    @Test("En una rama que se está preparando la hoja no se abre: avisa, como el +")
    func preparing() async throws {
        let world = TestWorld()
        let repo = GitRepo()
        let store = world.makeStore()
        await store.addProject(at: repo.path)
        let project = try #require(store.repoProjects.first)
        #expect(await store.createBranch(NewBranchRequest(projectId: project.id, name: "nueva", isNew: true, mode: .worktree,
                                                          copyIgnored: false, setupCommand: "npm ci")) == nil)
        let branch = try #require(store.project(project.id)?.branches.first { $0.name == "nueva" })
        store.openNewSession(branchId: branch.id, kind: .claude)
        #expect(store.newSessionTarget == nil)
        #expect(store.undoAction?.message == "La sesión estará disponible cuando termine la preparación")
    }

    @Test("⇧⌘T abre la hoja donde ⌘T crearía la sesión, con el mismo agente; ⌘T sigue sin preguntar")
    func shortcut() throws {
        let world = TestWorld()
        let store = world.makeStore()
        let branch = try #require(store.scratchProject?.branches.first)
        store.select(.branch(branch.id))
        store.requestNewSession(branchId: branch.id, kind: .codex)
        HiveNavigator.newSessionWithPrompt(store)
        #expect(store.newSessionTarget?.branchId == branch.id && store.newSessionTarget?.kind == .codex)
        #expect(store.isBusyForRestart)
        store.newSessionTarget = nil
        HiveNavigator.newSession(store)
        #expect(store.newSessionTarget == nil && store.scratchProject?.allSessions.count == 2)
        #expect(store.scratchProject?.allSessions.allSatisfy { $0.start == nil } == true)
    }
}
