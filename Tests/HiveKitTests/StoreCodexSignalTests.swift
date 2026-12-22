import AppKit
import Foundation
import HiveCore
import Testing
@testable import HiveKit

@MainActor
extension HiveTerminalView {
    /// La señal de estado tal como la manda el agente (OSC 7501), por el camino de la salida real.
    func receiveSignal(_ fields: String) {
        receive(Array("\u{1B}]7501;\(fields)\u{1B}\\".utf8)[...])
    }
}

@MainActor
@Suite("Store: Codex pide permiso o se corta")
struct StoreCodexSignalTests {
    static let permission = "state=blocked:app=codex:kind=permission"

    @Test("Codex pide permiso: «Necesita permiso» y aviso, aunque el título siga parpadeando")
    func permission() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("creá el archivo\r".utf8)[...])
        terminal.receiveSignal("state=working:app=codex")
        #expect(rt.status == .working)

        terminal.receiveSignal(Self.permission)
        #expect(await waitUntil { rt.status == .attention })
        #expect(rt.notice == AgentEventInterpreter.permissionNotification)
        #expect(rt.unseen && w.world.badge == "1")
        #expect(try w.activity == Activity(attention: 1))
        #expect(w.store.permissionCount == 1)
        let post = try #require(w.world.notifier.posts.last)
        #expect(post.subtitle.hasSuffix(" · Necesita permiso") && post.kind == .permission)

        // Mientras espera, Codex cambia el título una vez por segundo: ni lo saca del estado ni repite el aviso.
        for second in 0..<20 {
            terminal.receive(Array("\u{1B}]0;\(second.isMultiple(of: 2) ? "Action Required" : "codex")\u{7}".utf8)[...])
            w.world.advance(1)
            w.store.tick()
        }
        terminal.receiveSignal(Self.permission)
        #expect(await waitUntil { rt.title == "codex" })
        #expect(rt.status == .attention)
        #expect(w.world.notifier.posts.count == 1)
    }

    @Test("Aprobado, vuelve a «Trabajando»; al terminar avisa una sola vez, con la respuesta")
    func approvedAndDone() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("creá el archivo\r".utf8)[...])
        terminal.receiveSignal(Self.permission)
        #expect(await waitUntil { rt.status == .attention })

        // «y» aprueba sin Enter: lo cuenta la señal.
        w.store.userInput(session.id, Array("y".utf8)[...])
        terminal.receiveSignal("state=working:app=codex")
        #expect(await waitUntil { rt.status == .working })
        #expect(rt.notice == nil && !rt.unseen && w.world.badge == nil)

        terminal.receiveSignal("state=done:app=codex")
        w.event(session, "notify", ["type": "agent-turn-complete", "thread-id": "t-1", "input-messages": ["creá el archivo"],
                                    "last-assistant-message": "Listo."])
        #expect(rt.status == .waiting)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(rt.status == .waiting)
        #expect(w.world.notifier.posts.map(\.body) == [AgentEventInterpreter.permissionNotification, "Listo."])
    }

    @Test("Esc rechaza el pedido: te toca, y una señal atrasada no la vuelve a poner a trabajar")
    func rejected() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("creá el archivo\r".utf8)[...])
        terminal.receiveSignal(Self.permission)
        #expect(await waitUntil { rt.status == .attention })
        w.store.userInput(session.id, [0x1B][...])
        #expect(rt.status == .waiting)
        w.store.handle(AgentSignal(app: "codex", state: .working), from: terminal, session: session.id)
        #expect(rt.status == .waiting)
        #expect(try w.current(session).pendingWork == nil)
    }

    @Test("Codex se corta por un error: «Se cortó» y un aviso para responder, no «Espera tu respuesta»")
    func failed() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("creá el archivo\r".utf8)[...])
        #expect(try w.current(session).pendingWork != nil)
        terminal.receiveSignal("state=working:app=codex")
        terminal.receiveSignal("state=error:app=codex")
        #expect(await waitUntil { rt.status == .failed })
        #expect(rt.notice == "Un error frenó el turno: fijate qué dice la terminal y reintentá")
        #expect(try w.activity == Activity(failed: 1))
        // No se retoma sola al reabrir: volvería a fallar sin que la veas.
        #expect(try w.current(session).pendingWork == nil)

        // Codex borra el error de su barra al escribir; acá sigue hasta que mandes algo. Y el silencio no avisa otra vez.
        terminal.receiveSignal("state=idle:app=codex")
        terminal.receive(Array("\u{1B}]0;después\u{7}".utf8)[...])
        #expect(await waitUntil { rt.title == "después" })
        w.world.advance(600)
        w.store.tick()
        #expect(rt.status == .failed)
        #expect(w.world.notifier.posts.count == 1)
        let post = try #require(w.world.notifier.posts.last)
        #expect(post.subtitle.hasSuffix(" · Se cortó") && post.kind == .turn)

        w.store.userInput(session.id, Array("probá de nuevo\r".utf8)[...])
        #expect(rt.status == .working && rt.notice == nil)
        #expect(try w.current(session).pendingWork != nil)
    }

    @Test("En Claude la misma señal no cambia nada: mandan sus hooks")
    func claudeIgnoresSignal() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        let terminal = try #require(rt.terminal)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        terminal.receiveSignal("state=blocked:app=claude-code:kind=permission")
        terminal.receive(Array("\u{1B}]0;después\u{7}".utf8)[...])
        #expect(await waitUntil { rt.title == "después" })
        #expect(rt.status == .working)
        #expect(w.world.notifier.posts.isEmpty)
    }

    @Test("La señal de una terminal que ya se reemplazó, o mientras se detiene, no cuenta")
    func staleTerminal() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        let blocked = AgentSignal(app: "codex", state: .blocked, need: .permission)
        w.store.handle(blocked, from: HiveTerminalView(frame: .zero), session: session.id)
        #expect(rt.status == .idle)
        rt.isStopping = true
        w.store.handle(blocked, from: terminal, session: session.id)
        #expect(rt.status == .idle && w.world.notifier.posts.isEmpty)
    }
}
