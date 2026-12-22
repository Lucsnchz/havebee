import Foundation
import HiveCore
import Testing
@testable import HiveKit

/// Un proyecto con una sesión abierta y una rama nueva que se está preparando.
@MainActor
private final class PreparationWorld {
    let world = TestWorld()
    let repo = GitRepo(name: "tienda")
    let store: AppStore
    let project: Project
    /// La sesión en la que venías escribiendo.
    let writing: UUID
    let branchId: UUID

    init(firstSession: SessionKind? = .claude, firstStart: SessionStart? = nil, launchesInBackground: Bool = false) async throws {
        world.launchesInBackground = launchesInBackground
        store = world.makeStore()
        await store.addProject(at: repo.path)
        project = try #require(store.repoProjects.first)
        store.requestNewSession(branchId: project.branches[0].id, kind: .claude)
        writing = try #require(store.project(project.id)?.allSessions.first?.id)
        store.activate(writing)
        store.consumeTerminalFocus(writing)
        let failure = await store.createBranch(.init(projectId: project.id, name: "nueva", isNew: true, mode: .worktree,
                                                     firstSession: firstSession, firstStart: firstStart, copyIgnored: false,
                                                     setupCommand: "composer install"))
        #expect(failure == nil)
        branchId = try #require(store.project(project.id)?.branches.first { $0.name == "nueva" }?.id)
        world.appActive = true
    }

    var branch: Branch { get throws { try #require(store.branchContext(branchId)?.branch) } }
    var run: CommandRun { get throws { try #require(store.commandRuns.first) } }

    func finish(code: Int32) throws {
        let run = try run
        store.commandExited(run.id, terminal: try #require(run.terminal), code: code)
    }
}

@MainActor
@Suite("Store: una rama termina de prepararse")
struct StorePreparationTests {
    @Test("Si seguís en esa rama, abre la primera sesión y le da el teclado, sin aviso del sistema")
    func watching() async throws {
        let w = try await PreparationWorld()
        #expect(w.store.selection == .branch(w.branchId))
        try w.finish(code: 0)
        let session = try #require(try w.branch.sessions.first)
        #expect(w.store.selection == .session(session.id) && w.store.focusTerminalRequest == session.id)
        #expect(w.store.undoAction?.message == "«nueva» está listo para usar")
        #expect(w.world.notifier.posts.isEmpty && w.store.runtimes[session.id]?.unseen == false)
    }

    @Test("Si estás escribiendo en otra sesión, la lanza de fondo: no cambia la pantalla ni se lleva el teclado")
    func elsewhere() async throws {
        let w = try await PreparationWorld()
        w.store.select(.session(w.writing))
        let launches = w.world.processes.launches.count
        try w.finish(code: 0)
        #expect(w.store.selection == .session(w.writing) && w.store.focusTerminalRequest == nil)
        let session = try #require(try w.branch.sessions.first)
        let rt = try #require(w.store.runtimes[session.id])
        #expect(try w.branch.sessions.count == 1 && session.kind == .claude)
        #expect(rt.isRunning && rt.status == .idle && rt.unseen)
        #expect(w.world.processes.launches.count == launches + 1)
        let path = try w.branch.worktreePath
        #expect(w.world.processes.launches.last?.directory == path)
        #expect(w.world.badge == "1")
        #expect(w.store.activity(of: [session]) == Activity(pending: 1))
        // Un solo aviso: el del sistema, sin la cápsula.
        #expect(w.world.notifier.posts.count == 1 && w.store.undoAction == nil && w.store.alert == nil)
        let post = try #require(w.world.notifier.posts.last)
        #expect(post.sessionId == session.id && post.title == "tienda › nueva" && post.subtitle == "Claude 1 · Lista")
        #expect(post.body == "Terminó la preparación de la rama: ya podés usarla." && post.kind == .info)
        // Tocarlo te lleva, sin lanzarla otra vez.
        w.store.openFromNotification(session.id)
        #expect(w.store.selection == .session(session.id) && !rt.unseen && w.world.badge == nil)
        #expect(w.world.processes.launches.count == launches + 1)
    }

    @Test("El pedido espera en la rama a que termine la preparación, y sale una sola vez aunque falle y reabras")
    func promptWaits() async throws {
        let start = SessionStart(prompt: "Agregá el cupón al checkout", model: "opus")
        let w = try await PreparationWorld(firstStart: start)
        let launches = w.world.processes.launches.count
        #expect(try w.branch.setupFirstStart == start)
        try w.finish(code: 1)
        #expect(try w.branch.setupFirstStart == start && w.branch.sessions.isEmpty)
        w.store.saveNow()
        w.store.shutdown()

        // Se cerró Havebee con la preparación fallida: sigue ahí, y al reintentar sale.
        let store = w.world.makeStore()
        #expect(store.branchContext(w.branchId)?.branch.setupFirstStart == start)
        #expect(w.world.processes.launches.count == launches)
        store.select(.branch(w.branchId))
        store.retryPreparation(w.branchId)
        let run = try #require(store.commandRuns.first)
        store.commandExited(run.id, terminal: try #require(run.terminal), code: 0)
        let branch = try #require(store.branchContext(w.branchId)?.branch)
        let id = try #require(branch.sessions.first?.id)
        #expect(branch.setupFirstStart == nil && branch.sessions.count == 1)
        store.activate(id)
        let launch = try #require(w.world.processes.launches.last)
        #expect(launch.args.suffix(2) == ["--", "Agregá el cupón al checkout"] && launch.args.contains("opus"))
        #expect(store.sessionContext(id)?.session.name == "Agregá el cupón al checkout")
        // La terminal de la preparación también se lanzó: el pedido salió una vez.
        #expect(w.world.processes.launches.filter { $0.args.contains("Agregá el cupón al checkout") }.count == 1)
    }

    @Test("Con un pedido y vos en otra sesión, avisa que ya empezó; queda sin ver recién cuando termina")
    func promptInBackground() async throws {
        let w = try await PreparationWorld(firstStart: SessionStart(prompt: "Agregá el cupón"))
        w.store.select(.session(w.writing))
        try w.finish(code: 0)
        let session = try #require(try w.branch.sessions.first)
        let rt = try #require(w.store.runtimes[session.id])
        #expect(w.store.selection == .session(w.writing) && w.store.focusTerminalRequest == nil)
        #expect(rt.status == .working && !rt.unseen && w.world.badge == nil)
        // Lanzarlo no es que haya empezado: lo dice el agente cuando recibe el pedido.
        #expect(w.world.notifier.posts.isEmpty)
        w.store.handle([HiveEvent(sessionId: session.id, source: "claude", name: "UserPromptSubmit",
                                  payload: ["prompt": "Agregá el cupón"], launchId: rt.launchId)])
        #expect(rt.status == .working && !rt.unseen && w.world.badge == nil)
        let post = try #require(w.world.notifier.posts.last)
        #expect(w.world.notifier.posts.count == 1 && post.subtitle == "Agregá el cupón · Trabajando…" && post.kind == .info)
        #expect(post.body == "Terminó la preparación de la rama: Claude Code ya empezó con tu pedido.")
        w.store.handle([HiveEvent(sessionId: session.id, source: "claude", name: "Stop",
                                  payload: ["last_assistant_message": "Listo"], launchId: rt.launchId)])
        #expect(rt.unseen && w.world.notifier.posts.count == 2)
    }

    @Test("Si el agente se queda preguntando algo al arrancar, lo dice; cuando empieza, ya no te espera")
    func promptStalled() async throws {
        let w = try await PreparationWorld(firstStart: SessionStart(prompt: "Agregá el cupón"))
        w.store.select(.session(w.writing))
        try w.finish(code: 0)
        let session = try #require(try w.branch.sessions.first)
        let rt = try #require(w.store.runtimes[session.id])
        for _ in 0..<8 { w.world.advance(1); w.store.tick() }
        let text = "Todavía no empezó con tu pedido: fijate qué pregunta"
        #expect(rt.status == .waiting && rt.unseen && w.world.badge == "1" && rt.notice == text)
        let stalled = try #require(w.world.notifier.posts.last)
        #expect(w.world.notifier.posts.count == 1 && stalled.body == text && stalled.subtitle == "Agregá el cupón · Tu turno")
        // Contestar desde el aviso elegiría algo en esa pregunta: solo se abre.
        #expect(stalled.kind == .info)

        w.store.handle([HiveEvent(sessionId: session.id, source: "claude", name: "UserPromptSubmit",
                                  payload: ["prompt": "Agregá el cupón"], launchId: rt.launchId)])
        #expect(rt.status == .working && !rt.unseen && w.world.badge == nil && rt.notice == nil)
        #expect(w.store.activity(of: [try #require(try w.branch.sessions.first)]) == Activity(working: 1))
        #expect(w.world.notifier.cleared.contains(session.id))
        #expect(w.world.notifier.posts.count == 2)
        #expect(w.world.notifier.posts.last?.body == "Terminó la preparación de la rama: Claude Code ya empezó con tu pedido.")
    }

    @Test("Si la abriste antes de que empiece, no te cuenta lo que ya viste")
    func openedBeforeStarting() async throws {
        let w = try await PreparationWorld(firstStart: SessionStart(prompt: "Agregá el cupón"))
        w.store.select(.session(w.writing))
        try w.finish(code: 0)
        let session = try #require(try w.branch.sessions.first)
        w.store.select(.session(session.id))
        w.store.activate(session.id)
        w.store.select(.session(w.writing))
        w.store.handle([HiveEvent(sessionId: session.id, source: "claude", name: "UserPromptSubmit",
                                  payload: ["prompt": "Agregá el cupón"], launchId: w.store.runtimes[session.id]?.launchId)])
        #expect(w.world.notifier.posts.isEmpty)
    }

    @Test("Si el agente no está instalado, no dice que ya la podés usar: queda cerrada, con cómo instalarlo")
    func missingAgent() async throws {
        let w = try await PreparationWorld(firstSession: .codex)
        w.store.select(.session(w.writing))
        w.world.processes.installed = ["claude"]
        try w.finish(code: 0)
        let session = try #require(try w.branch.sessions.first)
        let rt = try #require(w.store.runtimes[session.id])
        #expect(!rt.isRunning && rt.status == .exited(nil) && rt.unseen)
        #expect(w.store.selection == .session(w.writing) && w.store.alert == nil)
        let post = try #require(w.world.notifier.posts.last)
        #expect(w.world.notifier.posts.count == 1 && post.sessionId == session.id && post.subtitle == "Codex 1 · No se abrió")
        #expect(post.body == "La rama está lista, pero no encontré Codex en esta computadora. En la sesión está cómo instalarlo.")
        // La tarjeta del Inicio dice lo mismo, y va donde cuenta: el riel también la suma.
        #expect(w.store.homePlaces.sections[session.id] == .waiting && w.store.activity(of: [session]) == Activity(pending: 1))
        #expect(SessionCard.summary(session: session, branchName: "nueva", runtime: rt) == .init(text: post.body, isNotice: true, failed: true))
        #expect(rt.terminal?.fullText().contains("No encontré `codex` en tu PATH") == true)
    }

    @Test("Si la carpeta ya no está, lo dice en el aviso y no con una alerta en el medio; al abrirla sí")
    func missingFolder() async throws {
        let w = try await PreparationWorld()
        w.store.select(.session(w.writing))
        try FileManager.default.removeItem(atPath: try #require(try w.branch.worktreePath))
        let launches = w.world.processes.launches.count
        try w.finish(code: 0)
        #expect(w.store.alert == nil && w.store.selection == .session(w.writing))
        #expect(w.world.processes.launches.count == launches)
        let post = try #require(w.world.notifier.posts.last)
        #expect(w.world.notifier.posts.count == 1 && post.subtitle == "Claude 1 · No se abrió")
        #expect(post.body.hasPrefix("Terminó la preparación, pero no encuentro la carpeta de la rama"))
        #expect(w.store.isMissing(try w.branch))
        // Ahora la abrís vos: ahí corresponde la alerta.
        w.store.openFromNotification(post.sessionId)
        w.store.activate(post.sessionId)
        #expect(w.store.alert?.title == "No encuentro la carpeta de «nueva»")
    }

    @Test("Si el agente se cierra con un error antes de que lo veas, avisa; si terminó bien, no")
    func diesUnseen() async throws {
        for code: Int32 in [1, 0] {
            let w = try await PreparationWorld()
            w.store.select(.session(w.writing))
            try w.finish(code: 0)
            let session = try #require(try w.branch.sessions.first)
            let rt = try #require(w.store.runtimes[session.id])
            w.store.processExited(session.id, terminal: try #require(rt.terminal), code: code)
            #expect(rt.status == (code == 0 ? .exited(0) : .crashed(1)) && rt.unseen)
            #expect(w.world.notifier.posts.count == (code == 0 ? 1 : 2))
        }
    }

    @Test("Si la abrís mientras todavía está arrancando, no hace falta avisar")
    func openedWhileLaunching() async throws {
        let w = try await PreparationWorld(launchesInBackground: true)
        w.store.select(.session(w.writing))
        try w.finish(code: 0)
        let session = try #require(try w.branch.sessions.first)
        let rt = try #require(w.store.runtimes[session.id])
        #expect(rt.isLaunching && w.world.notifier.posts.isEmpty)
        w.store.select(.session(session.id))
        #expect(await waitUntil { rt.isRunning })
        #expect(!rt.unseen && w.world.notifier.posts.isEmpty)
    }

    @Test("Codex lanzado de fondo que pregunta algo antes de empezar: el aviso dice que te necesita")
    func asksBeforeStarting() async throws {
        let w = try await PreparationWorld(firstSession: .codex)
        w.store.select(.session(w.writing))
        try w.finish(code: 0)
        let session = try #require(try w.branch.sessions.first)
        let rt = try #require(w.store.runtimes[session.id])
        rt.terminal?.receiveSignal("state=blocked:app=codex:kind=question:id=startup/update")
        #expect(await waitUntil { rt.status == .attention })
        let post = try #require(w.world.notifier.posts.last)
        // Reemplaza al anterior: es el aviso de la misma sesión.
        #expect(post.sessionId == session.id && w.world.notifier.posts.first?.sessionId == session.id)
        #expect(post.subtitle == "Codex 1 · Necesita permiso" && post.body == "Te pregunta algo antes de empezar")
        #expect(w.world.badge == "1" && w.store.selection == .session(w.writing))
    }

    @Test("Con Havebee detrás de otra app también avisa, aunque hayas dejado esa rama abierta")
    func appInBackground() async throws {
        let w = try await PreparationWorld(firstSession: .shell)
        w.world.appActive = false
        try w.finish(code: 0)
        #expect(w.store.selection == .branch(w.branchId))
        #expect(w.world.notifier.posts.map(\.subtitle) == ["Terminal 1 · Abierta"])
        #expect(try w.branch.sessions.count == 1)
    }

    @Test("Sin primera sesión, avisa de la rama y al tocarlo la abre")
    func withoutSession() async throws {
        let w = try await PreparationWorld(firstSession: nil)
        w.store.select(.session(w.writing))
        try w.finish(code: 0)
        #expect(w.store.selection == .session(w.writing) && w.store.undoAction == nil)
        #expect(try w.branch.sessions.isEmpty)
        let post = try #require(w.world.notifier.posts.last)
        #expect(w.world.notifier.posts.count == 1 && post.sessionId == w.branchId && post.subtitle == "Lista para usar")
        w.store.openFromNotification(post.sessionId)
        #expect(w.store.selection == .branch(w.branchId))
    }

    @Test("Si falla, avisa sin alerta en el medio; al tocarlo ves la salida, y reintentar bien lo reemplaza")
    func failure() async throws {
        let w = try await PreparationWorld()
        w.store.select(.session(w.writing))
        try w.finish(code: 1)
        #expect(w.store.alert == nil && w.store.selection == .session(w.writing))
        #expect(try w.branch.setupCommand != nil && w.branch.sessions.isEmpty)
        let post = try #require(w.world.notifier.posts.last)
        #expect(w.world.notifier.posts.count == 1)
        #expect(post.sessionId == w.branchId && post.subtitle == "La preparación no terminó" && post.kind == .info)
        w.store.dockExpanded = false
        w.store.openFromNotification(post.sessionId)
        #expect(w.store.selection == .branch(w.branchId))
        let runId = try w.run.id
        #expect(w.store.dockExpanded && w.store.dockRunId == runId)

        w.store.retryPreparation(w.branchId)
        w.store.select(.session(w.writing))
        try w.finish(code: 0)
        #expect(w.world.notifier.cleared.contains(w.branchId))
        #expect(w.world.notifier.posts.count == 2)
        #expect(try w.branch.sessions.count == 1)
    }

    @Test("Si falla con la rama a la vista, si la detenés vos o si salís de la app, no avisa")
    func quietFailures() async throws {
        let w = try await PreparationWorld()
        try w.finish(code: 1)
        #expect(w.world.notifier.posts.isEmpty && w.store.alert == nil)

        w.store.retryPreparation(w.branchId)
        w.store.select(.session(w.writing))
        w.store.stopRun(try w.run.id)
        try w.finish(code: 130)
        #expect(w.world.notifier.posts.isEmpty && w.store.alert == nil)
        #expect(try w.branch.setupCommand != nil)

        w.store.retryPreparation(w.branchId)
        w.store.shutdown()
        try w.finish(code: 1)
        #expect(w.world.notifier.posts.isEmpty)
    }
}
