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
        // El aviso llega por otro camino: vale recién cuando la señal dice que terminó.
        #expect(await waitUntil { rt.status == .waiting })
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(rt.status == .waiting)
        #expect(w.world.notifier.posts.map(\.body) == [AgentEventInterpreter.permissionNotification, "Listo."])
    }

    /// Pasan los segundos con el título de Codex parpadeando, como hace mientras espera.
    private func blink(_ w: AgentNoticeWorld, _ terminal: HiveTerminalView, seconds: Int) {
        for second in 0..<seconds {
            terminal.receive(Array("\u{1B}]0;\(second.isMultiple(of: 2) ? "Action Required" : "codex")\u{7}".utf8)[...])
            w.world.advance(1)
            w.store.tick()
        }
    }

    @Test("Dos permisos seguidos: aprobar el primero no la saca de «Necesita permiso» si Codex sigue frenado")
    func secondPermission() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.world.appActive = true
        w.store.select(.session(session.id))
        w.store.userInput(session.id, Array("creá los archivos\r".utf8)[...])
        terminal.receiveSignal("state=working:app=codex")
        terminal.receiveSignal(Self.permission)
        #expect(await waitUntil { rt.status == .attention })
        // El segundo pedido ocupa el lugar del primero: para Codex nada cambió, así que no repite la señal.
        w.store.userInput(session.id, [13][...])
        w.store.select(nil)
        blink(w, terminal, seconds: 600)
        #expect(await waitUntil { rt.title == "codex" })
        #expect(rt.status == .attention && w.store.permissionCount == 1)
        #expect(try w.activity == Activity(attention: 1))
        // Te fuiste sin verlo: avisa, una sola vez.
        #expect(rt.notice == "Sigue esperando que le respondas" && w.world.badge == "1")
        #expect(w.world.notifier.posts.map(\.body) == ["Sigue esperando que le respondas"])

        w.store.userInput(session.id, [13][...])
        terminal.receiveSignal("state=working:app=codex")
        #expect(await waitUntil { rt.status == .working })
        w.wait(seconds: 5)
        #expect(w.store.permissionCount == 0 && w.world.badge == nil && w.world.notifier.posts.count == 1)
    }

    @Test("Si viste el pedido y te fuiste sin contestarlo, o contestaste y seguís ahí, no avisa de nuevo")
    func alreadySeen() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("creá los archivos\r".utf8)[...])
        w.store.handle(AgentSignal(app: "codex", state: .blocked, need: .permission), from: terminal, session: session.id)
        #expect(w.world.notifier.posts.count == 1)
        w.world.appActive = true
        w.store.select(.session(session.id))
        w.store.activate(session.id)
        w.store.userInput(session.id, Array("\u{1B}[B".utf8)[...]) // solo eligió otra opción
        w.store.select(nil)
        w.wait(seconds: 10)
        #expect(rt.status == .attention && !rt.unseen)

        w.store.select(.session(session.id))
        w.store.userInput(session.id, Array("y".utf8)[...])
        w.wait(seconds: 10) // el segundo pedido quedó a la vista
        w.store.select(nil)
        w.wait(seconds: 10)
        #expect(rt.status == .attention && !rt.unseen && w.world.badge == nil)
        #expect(w.world.notifier.posts.count == 1)
    }

    @Test("Esc rechaza el pedido y frena el turno: te toca, sin aviso ni nada pendiente")
    func rejected() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("creá el archivo\r".utf8)[...])
        terminal.receiveSignal(Self.permission)
        #expect(await waitUntil { rt.status == .attention })
        w.store.userInput(session.id, [0x1B][...])
        // Al cerrar el pedido el turno todavía corre un instante.
        terminal.receiveSignal("state=working:app=codex")
        terminal.receiveSignal("state=idle:app=codex")
        #expect(await waitUntil { rt.status == .waiting })
        #expect(w.world.notifier.posts.count == 1)
        #expect(try w.current(session).pendingWork == nil)
    }

    @Test("Esc rechaza un pedido que no frena el turno: vuelve a «Trabajando», y un error después se avisa")
    func rejectedAndGoesOn() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("creá el archivo\r".utf8)[...])
        terminal.receiveSignal(Self.permission)
        #expect(await waitUntil { rt.status == .attention })
        w.store.userInput(session.id, [0x1B][...])
        terminal.receiveSignal("state=working:app=codex")
        #expect(await waitUntil { rt.status == .working })
        #expect(w.world.badge == nil)
        #expect(try w.current(session).pendingWork != nil)
        terminal.receiveSignal("state=error:app=codex")
        #expect(await waitUntil { rt.status == .failed })
        #expect(w.world.notifier.posts.count == 2 && w.world.badge == "1")
    }

    @Test("Ctrl+C o Esc que no frenan el turno: los permisos y el error que siguen se ven y se avisan", arguments: [[3], [0x1B]] as [[UInt8]])
    func keysThatDoNotStop(key: [UInt8]) async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("creá el archivo\r".utf8)[...])
        terminal.receiveSignal("state=working:app=codex")
        #expect(await waitUntil { rt.turnSignal == .working })
        // Había algo escrito, o un menú abierto: Codex lo borra y sigue, sin señal nueva.
        w.store.userInput(session.id, Array("mejor no".utf8)[...])
        w.store.userInput(session.id, key[...])
        #expect(rt.status == .working)
        terminal.receiveSignal(Self.permission)
        #expect(await waitUntil { rt.status == .attention })
        w.store.userInput(session.id, Array("y".utf8)[...])
        terminal.receiveSignal("state=working:app=codex")
        #expect(await waitUntil { rt.status == .working })
        #expect(w.store.permissionCount == 0)

        w.store.userInput(session.id, key[...])
        terminal.receiveSignal("state=error:app=codex")
        #expect(await waitUntil { rt.status == .failed })
        #expect(w.world.notifier.posts.last?.subtitle.hasSuffix(" · Se cortó") == true && w.world.badge == "1")
    }

    @Test("Ctrl+C o Esc que sí frenan el turno: te toca, sin aviso ni nada pendiente", arguments: [[3], [0x1B]] as [[UInt8]])
    func interrupted(key: [UInt8]) async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        // Antes de que Codex cuente que arrancó, manda la tecla; su señal llega un instante después.
        w.store.userInput(session.id, Array("creá el archivo\r".utf8)[...])
        w.store.userInput(session.id, key[...])
        #expect(rt.status == .waiting)
        terminal.receiveSignal("state=working:app=codex")
        #expect(await waitUntil { rt.status == .working })
        terminal.receiveSignal("state=idle:app=codex")
        #expect(await waitUntil { rt.status == .waiting })

        w.store.userInput(session.id, Array("ahora sí\r".utf8)[...])
        terminal.receiveSignal("state=working:app=codex")
        #expect(await waitUntil { rt.turnSignal == .working })
        w.store.userInput(session.id, key[...])
        terminal.receiveSignal("state=idle:app=codex")
        #expect(await waitUntil { rt.status == .waiting })
        #expect(w.world.notifier.posts.isEmpty)
        #expect(try w.current(session).pendingWork == nil)
    }

    @Test("Al reiniciarla mientras trabaja, el turno que se corta al cerrar sigue pendiente para retomarlo")
    func restarting() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("creá el archivo\r".utf8)[...])
        w.store.handle(AgentSignal(app: "codex", state: .working), from: terminal, session: session.id)
        rt.status = .stopping(restarting: true)
        w.store.handle(AgentSignal(app: "codex", state: .idle), from: terminal, session: session.id)
        #expect(rt.status == .stopping(restarting: true))
        #expect(try w.current(session).pendingWork != nil)
    }

    @Test("El aviso atrasado de un turno que terminó no tapa el permiso que pide el siguiente")
    func lateNotify() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("creá el archivo\r".utf8)[...])
        terminal.receiveSignal(Self.permission)
        #expect(await waitUntil { rt.status == .attention })
        w.event(session, "notify", ["type": "agent-turn-complete", "thread-id": "t-1", "input-messages": ["Hola"],
                                    "last-assistant-message": "Listo."])
        #expect(rt.status == .attention && w.store.permissionCount == 1 && w.world.notifier.posts.count == 1)
        // La respuesta igual queda en la tarjeta y en el historial.
        #expect(try w.current(session).lastMessage == "Listo.")
    }

    /// Codex avisa que un turno terminó, con su respuesta.
    private func turnEnded(_ w: AgentNoticeWorld, _ session: Session, _ reply: String) {
        w.event(session, "notify", ["type": "agent-turn-complete", "thread-id": "t-1", "input-messages": ["Pedido"],
                                    "last-assistant-message": .string(reply)])
    }

    @Test("Con otro pedido en cola sigue «Trabajando»; avisa una vez, con la última respuesta, llegue antes o después de la señal",
          arguments: [true, false])
    func queuedTurns(replyFirst: Bool) throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        func signal(_ state: AgentSignal.State) { w.store.handle(AgentSignal(app: "codex", state: state), from: terminal, session: session.id) }
        rt.lastOutput = .distantFuture // mientras trabaja anima el título
        w.store.userInput(session.id, Array("el primero\r".utf8)[...])
        signal(.working)
        w.store.userInput(session.id, Array("el segundo".utf8)[...])
        w.store.userInput(session.id, [9][...]) // Tab: queda en cola
        // Pasa al segundo sin dejar de decir que trabaja.
        turnEnded(w, session, "Listo el primero.")
        w.wait(seconds: 60)
        #expect(rt.status == .working && !rt.unseen && w.world.badge == nil && w.world.notifier.posts.isEmpty)
        #expect(try w.current(session).lastMessage == "Listo el primero.")
        #expect(try w.current(session).pendingWork != nil && w.store.workingCount == 1 && w.store.isBusyForRestart)
        #expect(w.store.restartSummary().resuming.count == 1)
        #expect(HiveAppDelegate.terminateReply(store: w.store) { _ in false } == .terminateCancel)

        if replyFirst {
            turnEnded(w, session, "Listo el segundo.")
            #expect(rt.status == .working)
            signal(.done)
        } else {
            signal(.done)
            #expect(rt.status == .working && w.world.notifier.posts.isEmpty, "falta la respuesta del segundo")
            w.wait(seconds: 1)
            turnEnded(w, session, "Listo el segundo.")
        }
        #expect(rt.status == .waiting && rt.unseen && w.world.badge == "1")
        #expect(try w.current(session).pendingWork == nil && !w.store.isBusyForRestart)
        w.wait(seconds: 10)
        #expect(w.world.notifier.posts.map(\.body) == ["Listo el segundo."] && rt.status == .waiting)
        #expect(w.store.history.load(session.id).filter { $0.role == .assistant }.map(\.text) == ["Listo el primero.", "Listo el segundo."])
    }

    @Test("Lo que dejaste en cola con Tab ya salió: al terminar se contesta desde el aviso y salir no pregunta")
    func queuedWithTab() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        func signal(_ state: AgentSignal.State) { w.store.handle(AgentSignal(app: "codex", state: state), from: terminal, session: session.id) }
        w.store.userInput(session.id, Array("hacé el checkout\r".utf8)[...])
        signal(.working)
        w.store.userInput(session.id, Array("y después los tests".utf8)[...])
        #expect(w.store.restartSummary().unsent == [session.name])
        w.store.userInput(session.id, [9][...])
        turnEnded(w, session, "Listo el checkout.")
        turnEnded(w, session, "Pasan los tests.")
        signal(.done)
        #expect(rt.status == .waiting && w.store.replyGate(session.id) == .open)
        #expect(w.store.restartSummary() == RestartSummary())
        #expect(HiveAppDelegate.terminateReply(store: w.store) { _ in false } == .terminateNow)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("hive-tab-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        #expect(ReplySender.send("dale", sessionId: session.id, store: w.store, pasteboard: pasteboard, activateApp: {}) == .typed)

        // Sin nada en marcha, Tab manda como Enter.
        rt.draft = PromptDraft()
        w.store.userInput(session.id, Array("otra cosa".utf8)[...])
        w.store.userInput(session.id, [9][...])
        #expect(!rt.draft.hasAnyLetter)
    }

    @Test("Un turno solo: el aviso que llega un instante antes que la señal vale apenas llega ella")
    func replyBeforeDone() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("uno\r".utf8)[...])
        // También si la Mac recién procesa lo que mandó por la terminal: el permiso ya estaba contestado.
        for state in [AgentSignal.State.working, .blocked] {
            w.store.handle(AgentSignal(app: "codex", state: state), from: terminal, session: session.id)
        }
        w.store.markSeen(rt)
        turnEnded(w, session, "Listo.")
        #expect(rt.status == .attention)
        for state in [AgentSignal.State.working, .done] {
            w.store.handle(AgentSignal(app: "codex", state: state), from: terminal, session: session.id)
        }
        #expect(rt.status == .waiting && rt.unseen && w.world.notifier.posts.last?.body == "Listo.")
    }

    @Test("Si el aviso del último turno no llega, a los pocos segundos te toca igual")
    func missingReply() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("uno\r".utf8)[...])
        w.store.handle(AgentSignal(app: "codex", state: .working), from: terminal, session: session.id)
        turnEnded(w, session, "Listo el primero.")
        rt.lastOutput = .distantFuture
        w.wait(seconds: 60)
        w.store.handle(AgentSignal(app: "codex", state: .done), from: terminal, session: session.id)
        w.wait(seconds: 2)
        #expect(rt.status == .working)
        w.wait(seconds: 1)
        #expect(rt.status == .waiting && w.world.notifier.posts.count == 1 && w.world.badge == "1")
    }

    @Test("Si la señal queda en «working» y Codex no sigue, al rato te toca y avisa; si contestás, vuelve a trabajar")
    func workingButQuiet() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("armá el plan\r".utf8)[...])
        w.store.handle(AgentSignal(app: "codex", state: .working), from: terminal, session: session.id)
        func work(seconds: Int) {
            for _ in 0..<seconds {
                w.world.advance(1)
                rt.lastOutput = w.world.now
                w.store.tick()
            }
        }
        // Lo último que dice es ese aviso: la señal no cambia más.
        for reply in ["¿Uso Stripe?", "¿Y en cuotas?"] {
            work(seconds: 20)
            turnEnded(w, session, reply)
            // Mientras haya algo nuevo en la terminal, puede ser otro turno.
            work(seconds: 60)
            // Al despertar la Mac todavía no hay salida.
            w.world.advance(3600)
            w.store.tick()
            #expect(rt.status == .working && w.world.notifier.posts.last?.body != reply)
            w.wait(seconds: 40)
            #expect(rt.status == .waiting && w.world.notifier.posts.last?.body == reply)
            #expect(!w.store.isBusyForRestart && w.store.replyGate(session.id) == .open)
            #expect(try w.current(session).pendingWork == nil)
            w.store.markSeen(rt)
            w.store.userInput(session.id, Array("sí\r".utf8)[...])
            #expect(rt.status == .working)
        }
        #expect(w.world.notifier.posts.count == 2)
    }

    @Test("El turno en cola se corta: «Se cortó», aunque el aviso del anterior llegue después; si lo frenás vos, sin aviso",
          arguments: [true, false])
    func queuedTurnStops(failed: Bool) throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        func signal(_ state: AgentSignal.State) { w.store.handle(AgentSignal(app: "codex", state: state), from: terminal, session: session.id) }
        w.store.userInput(session.id, Array("uno\r".utf8)[...])
        signal(.working)
        if failed {
            signal(.error)
            turnEnded(w, session, "Listo el primero.")
        } else {
            turnEnded(w, session, "Listo el primero.")
            w.store.userInput(session.id, [0x1B][...])
            signal(.idle)
        }
        w.wait(seconds: 10)
        #expect(rt.status == (failed ? .failed : .waiting))
        #expect(w.world.notifier.posts.map(\.body) == (failed ? ["Un error frenó el turno: fijate qué dice la terminal y reintentá"] : []))

        // El turno siguiente avisa con lo suyo.
        w.store.userInput(session.id, Array("otra cosa\r".utf8)[...])
        signal(.working)
        rt.lastOutput = .distantFuture
        w.wait(seconds: 10)
        signal(.done)
        turnEnded(w, session, "Ahora sí.")
        #expect(rt.status == .waiting && w.world.notifier.posts.last?.body == "Ahora sí.")
    }

    @Test("Al despertar la Mac, un Codex que dice que trabaja no pasa a «Tu turno» por el silencio; sin la señal, sí",
          arguments: [true, false])
    func asleep(signals: Bool) throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("migrá todo\r".utf8)[...])
        if signals { w.store.handle(AgentSignal(app: "codex", state: .working), from: terminal, session: session.id) }
        w.world.advance(30)
        rt.lastOutput = w.world.now
        w.world.advance(3600)
        w.store.tick()
        #expect(rt.status == (signals ? .working : .waiting))
        #expect(w.world.notifier.posts.map(\.body) == (signals ? [] : ["Espera tu respuesta."]))
        #expect(try (w.current(session).pendingWork != nil) == signals)
        guard signals else { return }

        // Terminó y su aviso se perdió: ahí sí decide el silencio.
        w.store.handle(AgentSignal(app: "codex", state: .done), from: terminal, session: session.id)
        w.wait(seconds: 1)
        #expect(rt.status == .waiting)
    }

    @Test("Un Codex viejo, sin la señal, sigue como siempre: cada turno que termina avisa")
    func withoutSignal() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        for reply in ["Uno.", "Dos."] {
            w.store.userInput(session.id, Array("dale\r".utf8)[...])
            #expect(rt.status == .working)
            turnEnded(w, session, reply)
            #expect(rt.status == .waiting && w.world.notifier.posts.last?.body == reply)
        }
        #expect(w.world.notifier.posts.count == 2)
    }

    @Test("Si se cierra o la reiniciás con un aviso esperando, no vuelve a «Tu turno» sola")
    func closedWhileHeld() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        w.store.userInput(session.id, Array("uno\r".utf8)[...])
        w.store.handle(AgentSignal(app: "codex", state: .working), from: terminal, session: session.id)
        turnEnded(w, session, "Listo el primero.")
        rt.lastOutput = .distantFuture
        w.wait(seconds: 60)
        w.store.handle(AgentSignal(app: "codex", state: .done), from: terminal, session: session.id)
        w.store.processExited(session.id, terminal: terminal, code: 0)
        w.wait(seconds: 10)
        #expect(rt.status == .exited(0))
        w.store.relaunch(session.id)
        w.wait(seconds: 10)
        #expect(rt.status == .idle && w.world.notifier.posts.isEmpty)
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

    @Test("Lo que Codex pregunta al arrancar se ve y se avisa; al contestarlo vuelve a «Lista»", arguments: [
        "kind=permission:id=startup/trust", "kind=permission:id=startup/hooks", "kind=question:id=startup/update",
    ])
    func startupQuestion(record: String) async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        terminal.receiveSignal("state=blocked:app=codex:\(record)")
        #expect(await waitUntil { rt.status == .attention })
        #expect(rt.notice == "Te pregunta algo antes de empezar" && w.world.badge == "1")
        // La charla puede estar abierta detrás de la pregunta, y elegir la respuesta no la da por trabajando.
        terminal.receiveSignal("state=idle:app=codex")
        w.store.userInput(session.id, [13][...])
        terminal.receive(Array("\u{1B}]0;después\u{7}".utf8)[...])
        #expect(await waitUntil { rt.title == "después" })
        #expect(rt.status == .attention)

        terminal.receiveSignal("state=clear:id=\(record.components(separatedBy: "id=")[1])")
        #expect(await waitUntil { rt.status == .idle })
        #expect(rt.notice == nil && !rt.unseen && w.world.badge == nil)
        #expect(w.world.notifier.posts.map(\.body) == ["Te pregunta algo antes de empezar"])

        // Desde ahí sigue como siempre.
        w.store.userInput(session.id, Array("creá el archivo\r".utf8)[...])
        terminal.receiveSignal("state=working:app=codex")
        terminal.receiveSignal(Self.permission)
        #expect(await waitUntil { rt.status == .attention })
        #expect(rt.notice == AgentEventInterpreter.permissionNotification)
    }

    @Test("Dos preguntas al arrancar, una detrás de la otra; las señales de sus subtareas no cuentan")
    func startupQuestions() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        // Estaba retomando una tarea: la pregunta no la da por perdida.
        w.store.userInput(session.id, Array("seguí\r".utf8)[...])
        terminal.receiveSignal("state=blocked:app=codex:kind=permission:id=agentes/1")
        terminal.receiveSignal("state=blocked:app=codex:kind=question:id=startup/update")
        #expect(await waitUntil { rt.status == .attention })
        #expect(rt.notice == "Te pregunta algo antes de empezar")
        terminal.receiveSignal("state=clear:id=startup/update")
        terminal.receiveSignal("state=blocked:app=codex:kind=permission:id=startup/trust")
        terminal.receive(Array("\u{1B}]0;otra\u{7}".utf8)[...])
        #expect(await waitUntil { rt.title == "otra" })
        // Sigue frenado por lo mismo: no hace falta otro aviso.
        #expect(rt.status == .attention && w.world.notifier.posts.count == 1)
        #expect(try w.current(session).pendingWork != nil)
        terminal.receiveSignal("state=clear:id=startup/trust")
        #expect(await waitUntil { rt.status == .idle })
        terminal.receiveSignal("state=working:app=codex")
        #expect(await waitUntil { rt.status == .working })
        // Si la charla ya trabajaba detrás, al contestar vuelve a eso.
        terminal.receiveSignal("state=blocked:app=codex:kind=permission:id=startup/hooks")
        #expect(await waitUntil { rt.status == .attention })
        terminal.receiveSignal("state=clear:id=startup/hooks")
        #expect(await waitUntil { rt.status == .working })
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
