import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// Un store con agentes en «Terminales» (con procesos falsos, sin git), que no estás mirando.
@MainActor
struct AgentNoticeWorld {
    let world = TestWorld()
    let store: AppStore

    init() { store = world.makeStore() }

    func open(_ kind: SessionKind) throws -> (Session, SessionRuntime) {
        let branch = try #require(store.scratchProject?.branches.first)
        store.requestNewSession(branchId: branch.id, kind: kind)
        let session = try #require(store.scratchProject?.branches.first?.sessions.last)
        store.activate(session.id)
        store.select(nil)
        return (session, try #require(store.runtimes[session.id]))
    }

    /// Un hook del agente de esa sesión.
    func event(_ session: Session, _ name: String, _ payload: JSONValue = [:]) {
        store.handle([HiveEvent(sessionId: session.id, source: session.kind.rawValue, name: name, payload: payload)])
    }

    /// Lo primero que avisa al arrancar: Claude y Grok con un hook, Codex con su señal.
    func started(_ session: Session) throws {
        guard session.kind == .codex else { return event(session, "SessionStart") }
        store.handle(AgentSignal(app: "codex", state: .idle), from: try #require(store.runtimes[session.id]?.terminal), session: session.id)
    }

    func current(_ session: Session) throws -> Session { try #require(store.sessionContext(session.id)?.session) }
    var activity: Activity { get throws { store.activity(of: try #require(store.scratchProject)) } }
}

@MainActor
@Suite("Store: un turno que se corta por un error")
struct StoreTurnFailureTests {
    @Test("Un corte es «Se cortó», con aviso para responder; no «Necesita permiso»")
    func failure() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "Stop", ["last_assistant_message": "Listo el checkout."])
        w.event(session, "UserPromptSubmit", ["prompt": "Ahora el carrito"])
        w.event(session, "StopFailure", ["error": "server_error", "last_assistant_message": "API Error: 529 Overloaded"])

        #expect(rt.status == .failed && rt.unseen)
        let post = try #require(w.world.notifier.posts.last)
        #expect(post.subtitle.hasSuffix(" · Se cortó"))
        #expect(post.body == "Anthropic está saturado: reintentá en un rato")
        #expect(post.kind == .turn) // tiene «Responder»
        #expect(w.world.badge == "1")
        #expect(try w.activity == Activity(failed: 1))
        // No cuenta como un permiso pendiente (ni pregunta al cerrarla: no hay nada en curso).
        #expect(w.store.permissionCount == 0)
        #expect(w.store.interruptConfirmation(.archive, of: session.id) == nil)
        // ⌘J la encuentra, como todo lo que no viste.
        #expect(HiveNavigator.waitingCandidates(w.store).contains { $0.sessionId == session.id && $0.unseen && !$0.needsPermission })

        // El error no queda como algo que dijo Claude: ni en el historial ni como última respuesta.
        #expect(w.store.history.load(session.id).map(\.text)
            == ["Listo el checkout.", "Ahora el carrito", "⚠︎ Se cortó: server_error"])
        #expect(try w.current(session).lastMessage == "Listo el checkout.")
        #expect(SessionCard.summary(session: try w.current(session), branchName: "main", title: nil, notice: rt.notice)
            == SessionCard.Summary(text: "Anthropic está saturado: reintentá en un rato", isNotice: true))
        #expect(rt.status.explained(by: rt.notice) == "Se cortó: Anthropic está saturado: reintentá en un rato")
    }

    @Test("Mirarla saca la marca del proyecto, pero la sesión sigue en rojo hasta que le escribas")
    func seenAndRetried() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        w.event(session, "StopFailure", ["error": "authentication_failed"])
        w.store.select(.session(session.id))
        w.store.activate(session.id)
        #expect(!rt.unseen && w.world.badge == nil)
        #expect(try w.activity == Activity())
        #expect(rt.status == .failed && rt.notice == "Tenés que volver a iniciar sesión (/login)")

        w.store.userInput(session.id, Array("seguí\r".utf8)[...])
        #expect(rt.status == .working && rt.notice == nil)
    }

    @Test("«Responder» desde el aviso de un corte escribe en la sesión")
    func reply() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        var sent: [UInt8] = []
        let typed = rt.terminal?.onUserInput
        rt.terminal?.onUserInput = { data in
            sent += data
            typed?(data)
        }
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        w.event(session, "StopFailure", ["error": "overloaded"])
        #expect(ReplySender.send("probá de nuevo", sessionId: session.id, store: w.store, activateApp: {}) == .typed)
        #expect(await waitUntil { sent.last == 13 })
        #expect(sent == Array("probá de nuevo".utf8) + [13])
        #expect(rt.status == .working)
        #expect(w.store.alert == nil)
    }

    @Test("La barra de la sesión y la tarjeta dicen por qué se cortó, en rojo")
    func views() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        w.event(session, "StopFailure", ["error": "server_error"])
        let project = try #require(w.store.scratchProject)
        let current = try w.current(session), notice = try #require(rt.notice)
        let view = VStack(spacing: 16) {
            SessionCard(project: project, branch: project.branches[0], session: current).frame(width: 300)
            SessionNoticeBar(status: .failed, notice: notice)
            SessionNoticeBar(status: .failed, notice: AgentEventInterpreter.stopFailureText("max_output_tokens")).frame(width: 340)
            HStack(spacing: 20) {
                ActivityBadge(activity: Activity(pending: 1, failed: 1))
                RailItem(project: project, isCurrent: false)
            }
        }
        .padding(20)
        .environment(w.store)
        let defaults = SnapshotDefaults()
        for rep in await Snapshot.render(view, size: CGSize(width: 640, height: 380), name: "avisos-01-se-corto", defaults: defaults.defaults) {
            #expect(Snapshot.distinctColors(rep) > 3)
        }
        // En la sesión abierta, la franja va entre la terminal y la barra de abajo.
        w.store.select(.session(session.id))
        rt.terminal?.feed(text: "> Hola\r\n\r\nAPI Error: 529 Overloaded\r\n")
        let open = NavigationStack { SessionDetailView(sessionId: session.id) }.environment(w.store)
        for rep in await Snapshot.render(open, size: CGSize(width: 900, height: 420), name: "avisos-03-sesion-cortada", defaults: defaults.defaults) {
            #expect(Snapshot.distinctColors(rep) > 3)
        }
    }
}
