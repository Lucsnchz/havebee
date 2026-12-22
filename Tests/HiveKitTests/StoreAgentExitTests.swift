import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
private extension AgentNoticeWorld {
    /// El proceso de la sesión termina con ese código (nil: lo mató una señal).
    func exit(_ rt: SessionRuntime, code: Int32?) throws {
        store.processExited(rt.sessionId, terminal: try #require(rt.terminal), code: code)
    }

    func work(_ session: Session) { event(session, "UserPromptSubmit", ["prompt": "Migrá la base"]) }
}

@MainActor
@Suite("Store: un agente que se cierra solo")
struct StoreAgentExitTests {
    @Test("Trabajando y sin que lo mires: en rojo, sin ver, un aviso, y al reabrirla retoma la tarea")
    func crashWhileWorking() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        let agent = try #require(try w.current(session).agentSessionId)
        w.world.dir.write("claude/projects/example/\(agent).jsonl", "{}\n")
        w.work(session)
        try w.exit(rt, code: 1)

        #expect(rt.status == .crashed(1) && rt.unseen && !rt.isRunning)
        #expect(rt.notice == "Claude dejó de correr a mitad de la tarea (código 1): reabrila para seguir.")
        #expect(w.world.badge == "1")
        #expect(try w.activity == Activity(failed: 1))
        #expect(w.world.notifier.posts.count == 1)
        let post = try #require(w.world.notifier.posts.last)
        #expect(post.subtitle.hasSuffix(" · Se cerró sola") && post.body == rt.notice)
        #expect(post.kind == .info) // sin «Responder»: no hay a quién escribirle

        // Tocar el aviso la muestra, sin relanzarla: primero ves qué dijo.
        w.store.openFromNotification(session.id)
        #expect(w.store.selection == .session(session.id))
        #expect(rt.status == .crashed(1) && !rt.unseen && w.world.badge == nil)
        w.store.relaunch(session.id)
        #expect(rt.status == .working && rt.notice == nil)
        #expect(w.world.processes.launches.last?.args.last == InterruptedWork.prompt)
    }

    @Test("También si pedía permiso, si te esperaba o si estaba en pausa", arguments: ["PermissionRequest", "Stop", "StopFailure"])
    func crashWhileWaiting(event: String) throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.work(session)
        w.event(session, event, ["tool_name": "Bash", "error": "rate_limit", "last_assistant_message": "Listo."])
        let posts = w.world.notifier.posts.count
        try w.exit(rt, code: nil)
        #expect(rt.status == .crashed(nil) && rt.unseen && w.world.badge == "1")
        #expect(w.world.notifier.posts.count == posts + 1)
        #expect(w.store.permissionCount == 0 && w.store.pausedCount == 0)
    }

    @Test("Si la estabas mirando, queda en rojo pero no avisa")
    func crashInFront() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.world.appActive = true
        w.store.select(.session(session.id))
        w.work(session)
        try w.exit(rt, code: 1)
        #expect(rt.status == .crashed(1) && !rt.unseen && w.world.badge == nil)
        #expect(w.world.notifier.posts.isEmpty)
    }

    @Test("Si ya avisé que se cortó y no la viste, el cierre no avisa de nuevo; si la viste, sí")
    func failedThenClosed() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.work(session)
        w.event(session, "StopFailure", ["error": "server_error"])
        try w.exit(rt, code: 1)
        #expect(rt.status == .crashed(1) && rt.unseen && w.world.badge == "1")
        #expect(rt.notice == "Claude dejó de correr (código 1): reabrila para seguir.")
        #expect(w.world.notifier.posts.count == 1)

        let (other, otherRt) = try w.open(.claude)
        w.work(other)
        w.event(other, "StopFailure", ["error": "server_error"])
        w.store.activate(other.id)
        try w.exit(otherRt, code: 1)
        #expect(otherRt.unseen && w.world.notifier.posts.count == 3)
    }

    @Test("No avisa si la detuviste, si cambiás de IA, si salís de la app o si terminó bien", arguments: [
        "stop", "switch", "shutdown", "clean", "/exit", "ctrl-c",
    ])
    func closedByYou(reason: String) throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.work(session)
        var code: Int32? = 1
        switch reason {
        case "stop": w.store.stop(session.id)
        case "switch": rt.isSwitchingAgent = true
        case "shutdown": w.store.shutdown()
        case "clean": code = 0
        case "/exit": w.store.userInput(session.id, Array("/exit\r".utf8)[...])
        default: w.store.userInput(session.id, [3])
        }
        try w.exit(rt, code: code)
        #expect(rt.status == .exited(code) && !rt.unseen && w.world.badge == nil)
        #expect(w.world.notifier.posts.isEmpty)
        #expect(try w.activity == Activity())
    }

    @Test("Archivada, o una Terminal: tampoco")
    func archivedAndShell() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.work(session)
        let terminal = try #require(rt.terminal)
        w.store.archive(session.id)
        w.store.processExited(session.id, terminal: terminal, code: 1)
        #expect(rt.status == .dormant && !rt.unseen)

        let (_, shell) = try w.open(.shell)
        try w.exit(shell, code: 1)
        #expect(shell.status == .exited(1) && !shell.unseen)
        #expect(w.world.notifier.posts.isEmpty && w.world.badge == nil)
    }

    @Test("Cerrarse bien no borra lo que tenías sin ver; detenerla vos, sí")
    func keepsUnseen() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.work(session)
        w.event(session, "Stop", ["last_assistant_message": "Listo."])
        #expect(rt.unseen && w.world.badge == "1")
        try w.exit(rt, code: 0)
        #expect(rt.status == .exited(0) && rt.unseen && w.world.badge == "1")
        #expect(try w.activity == Activity(pending: 1))
        #expect(w.world.notifier.posts.count == 1)
        w.store.activate(session.id)
        #expect(!rt.unseen && w.world.badge == nil)

        let (other, otherRt) = try w.open(.claude)
        w.work(other)
        w.event(other, "Stop", ["last_assistant_message": "Listo."])
        w.store.stop(other.id)
        try w.exit(otherRt, code: 143)
        #expect(otherRt.status == .exited(143) && !otherRt.unseen && w.world.badge == nil)
        #expect(w.world.notifier.cleared.contains(other.id))
    }

    @Test("Un mismo hecho avisa una sola vez, aunque lo cuenten varios hooks y después se cierre", arguments: [
        (["PermissionRequest", "permission_prompt"], nil, 1),
        (["Stop", "idle_prompt"], 0, 1),
        (["StopFailure", "idle_prompt"], 1, 1),
        // El permiso y que se haya cerrado sin esperarlo son dos cosas.
        (["PermissionRequest", "permission_prompt"], 1, 2),
    ] as [([String], Int32?, Int)])
    func oneNoticePerFact(events: [String], code: Int32?, notices: Int) throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.work(session)
        for name in events {
            if name.hasSuffix("_prompt") {
                w.event(session, "Notification", ["notification_type": .string(name), "message": "Claude te espera"])
            } else {
                w.event(session, name, ["tool_name": "Bash", "error": "server_error", "last_assistant_message": "Listo."])
            }
        }
        if let code { try w.exit(rt, code: code) }
        #expect(w.world.notifier.posts.count == notices)
        #expect(rt.unseen && w.world.badge == "1")
    }

    @Test("Los hooks que llegan después de que se cerró no la reviven")
    func lateHooks() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.work(session)
        try w.exit(rt, code: 1)
        w.event(session, "PreToolUse", ["tool_name": "Bash"])
        w.event(session, "Stop", ["last_assistant_message": "Listo."])
        #expect(rt.status == .crashed(1) && w.world.notifier.posts.count == 1)
    }

    @Test("La tarjeta, la fila y la sesión abierta lo muestran en rojo, con «Reanudar conversación»")
    func views() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.work(session)
        rt.terminal?.feed(text: "> Migrá la base\r\n\r\nKilled: 9\r\n")
        try w.exit(rt, code: 137)
        let project = try #require(w.store.scratchProject)
        let current = try w.current(session)
        let card = VStack(spacing: 16) {
            SessionCard(project: project, branch: project.branches[0], session: current).frame(width: 300)
            SessionRow(project: project, branch: project.branches[0], session: current).frame(width: 240)
            RailItem(project: project, isCurrent: false)
        }
        .padding(20)
        .environment(w.store)
        let defaults = SnapshotDefaults()
        for rep in await Snapshot.render(card, size: CGSize(width: 380, height: 280), name: "avisos-05-se-cerro-sola", defaults: defaults.defaults) {
            #expect(Snapshot.distinctColors(rep) > 3)
        }
        w.store.select(.session(session.id))
        let open = NavigationStack { SessionDetailView(sessionId: session.id) }.environment(w.store)
        for rep in await Snapshot.render(open, size: CGSize(width: 900, height: 420), name: "avisos-06-sesion-cerrada-sola", defaults: defaults.defaults) {
            #expect(Snapshot.distinctColors(rep) > 3)
        }
    }
}
