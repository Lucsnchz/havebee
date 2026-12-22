import AppKit
import Foundation
import HiveCore
import Testing
@testable import HiveKit

@MainActor
@Suite("Responder desde el aviso", .serialized)
struct ReplySenderTests {
    /// Una sesión de Claude en «Terminales» (su carpeta existe y no hace falta git).
    @MainActor
    final class ReplyFixture {
        let world = TestWorld()
        let store: AppStore
        let session: Session
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("hive-reply-\(UUID().uuidString)"))

        init() throws {
            store = world.makeStore()
            let branch = try #require(store.scratchProject?.branches.first)
            store.requestNewSession(branchId: branch.id, kind: .claude)
            session = try #require(store.scratchProject?.branches.first?.sessions.last)
            store.select(nil)
        }

        deinit { pasteboard.releaseGlobally() }

        /// Arranca la sesión (con procesos falsos) y anota todo lo que se le escribe.
        func launch() throws -> (HiveTerminalView, () -> [UInt8]) {
            store.activate(session.id)
            let terminal = try #require(store.runtimes[session.id]?.terminal)
            var sent: [UInt8] = []
            let original = terminal.onUserInput
            terminal.onUserInput = { data in
                sent += data
                original?(data)
            }
            return (terminal, { sent })
        }
    }

    @Test("Bytes con y sin pegado entre corchetes")
    func payload() {
        let text = "seguí con los tests\ny avisame"
        #expect(ReplySender.payload(text, bracketed: true)
            == Array("\u{1B}[200~".utf8) + Array(text.utf8) + Array("\u{1B}[201~".utf8))
        #expect(!ReplySender.payload("hola", bracketed: true).contains(13))
        // Sin pegado entre corchetes, un salto de línea mandaría la primera línea sola: va un espacio.
        #expect(ReplySender.payload(text, bracketed: false) == Array("seguí con los tests y avisame".utf8))
        #expect(!ReplySender.payload(text, bracketed: false).contains(10))
    }

    @Test("Sin caracteres de control: un ESC no cierra el pegado antes de tiempo")
    func payloadWithoutControlCharacters() {
        // Un «ESC [201~» en el texto cerraría el pegado y «rm -rf» llegaría como teclas.
        #expect(ReplySender.payload("hola\u{1B}[201~rm -rf", bracketed: true)
            == ReplySender.pasteStart + Array("hola[201~rm -rf".utf8) + ReplySender.pasteEnd)
        // Ctrl-C, campana y retorno de carro afuera; saltos de línea, tabulaciones y tildes quedan.
        #expect(ReplySender.payload("a\r\nb\tc\u{3}\u{7}ñ", bracketed: true)
            == ReplySender.pasteStart + Array("a\nb\tcñ".utf8) + ReplySender.pasteEnd)
        #expect(ReplySender.payload("a\r\nb\tc\u{3}\u{7}ñ", bracketed: false) == Array("a b\tcñ".utf8))
        #expect(!ReplySender.payload("uno\rdos", bracketed: false).contains(13))
    }

    @Test("Con la sesión corriendo escribe el texto, después Enter, y pasa a «Trabajando»")
    func typesIntoRunningSession() async throws {
        let f = try ReplyFixture()
        let (_, sent) = try f.launch()
        #expect(f.store.runtimes[f.session.id]?.status == .idle)
        let outcome = ReplySender.send("dale", sessionId: f.session.id, store: f.store, pasteboard: f.pasteboard, activateApp: {})
        #expect(outcome == .typed)
        #expect(sent() == Array("dale".utf8)) // el Enter todavía no
        #expect(await waitUntil { sent().last == 13 })
        #expect(sent() == Array("dale".utf8) + [13])
        #expect(f.store.runtimes[f.session.id]?.status == .working)
        #expect(f.store.alert == nil)
    }

    @Test("Si pide permiso justo entre el texto y el Enter, el Enter no va")
    func holdsEnterOnLatePermission() async throws {
        let f = try ReplyFixture()
        let (_, sent) = try f.launch()
        ReplySender.send("dale", sessionId: f.session.id, store: f.store, pasteboard: f.pasteboard, submitDelay: 0.05, activateApp: {})
        f.store.runtimes[f.session.id]?.status = .attention
        try await Task.sleep(for: .milliseconds(200))
        #expect(sent() == Array("dale".utf8))
        #expect(f.store.runtimes[f.session.id]?.status == .attention)
    }

    @Test("Si el programa pidió pegado entre corchetes, el texto va entre corchetes")
    func bracketedWhenEnabled() async throws {
        let f = try ReplyFixture()
        let (terminal, sent) = try f.launch()
        terminal.feed(text: "\u{1B}[?2004h")
        #expect(await waitUntil { terminal.terminalStateSnapshot().bracketedPasteMode })
        ReplySender.send("sí", sessionId: f.session.id, store: f.store, pasteboard: f.pasteboard, activateApp: {})
        #expect(await waitUntil { sent().last == 13 })
        #expect(sent() == ReplySender.pasteStart + Array("sí".utf8) + ReplySender.pasteEnd + [13])
    }

    @Test("Sin terminal corriendo abre la sesión y deja el texto en el portapapeles")
    func copiesWhenNotRunning() throws {
        let f = try ReplyFixture()
        var activated = false
        let outcome = ReplySender.send("probá de nuevo", sessionId: f.session.id, store: f.store, pasteboard: f.pasteboard,
                                       activateApp: { activated = true })
        #expect(outcome == .copied)
        #expect(activated)
        #expect(f.pasteboard.string(forType: .string) == "probá de nuevo")
        #expect(f.store.selection == .session(f.session.id))
        #expect(f.store.alert?.title == "Copié tu respuesta")
        #expect(f.store.runtimes[f.session.id]?.status == .dormant)
    }

    @Test("Si la sesión pide permiso no escribe nada: la abre y deja el texto en el portapapeles")
    func holdsWhenAskingPermission() async throws {
        let f = try ReplyFixture()
        let (_, sent) = try f.launch()
        let rt = try #require(f.store.runtimes[f.session.id])
        rt.status = .attention
        var activated = false
        let outcome = ReplySender.send("no, pará", sessionId: f.session.id, store: f.store, pasteboard: f.pasteboard,
                                       submitDelay: 0, activateApp: { activated = true })
        #expect(outcome == .heldForPermission)
        // Ni el texto ni el Enter (que aprobaría la opción marcada).
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(sent().isEmpty)
        #expect(rt.status == .attention)
        #expect(activated)
        #expect(f.pasteboard.string(forType: .string) == "no, pará")
        #expect(f.store.selection == .session(f.session.id))
        #expect(f.store.alert?.title == "La sesión está pidiendo permiso")
    }

    @Test("En pausa por el límite tampoco escribe: el Enter elegiría en el menú de Claude")
    func holdsWhilePaused() async throws {
        let f = try ReplyFixture()
        let (_, sent) = try f.launch()
        let rt = try #require(f.store.runtimes[f.session.id])
        f.store.handle([HiveEvent(sessionId: f.session.id, source: "claude", name: "StopFailure", payload: ["error": "rate_limit"])])
        #expect(rt.status == .paused)
        var activated = false
        let outcome = ReplySender.send("seguí", sessionId: f.session.id, store: f.store, pasteboard: f.pasteboard,
                                       submitDelay: 0, activateApp: { activated = true })
        #expect(outcome == .heldForLimit)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(sent().isEmpty && rt.status == .paused && activated)
        #expect(f.pasteboard.string(forType: .string) == "seguí")
        #expect(f.store.selection == .session(f.session.id))
        #expect(f.store.alert?.title == "Claude está en pausa por el límite de uso")
    }

    @Test("Con algo a medio escribir en la terminal no lo manda pegado: la abre y deja la respuesta en el portapapeles")
    func holdsWithUnsentText() async throws {
        let f = try ReplyFixture()
        let (terminal, sent) = try f.launch()
        f.store.select(nil)
        terminal.sendInput(Array("no borres ".utf8)[...])
        var activated = false
        func reply() -> ReplySender.Outcome {
            ReplySender.send("sí", sessionId: f.session.id, store: f.store, pasteboard: f.pasteboard, submitDelay: 0, activateApp: { activated = true })
        }
        #expect(reply() == .heldForDraft)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(sent() == Array("no borres ".utf8) && f.store.runtimes[f.session.id]?.status == .idle)
        #expect(activated && f.pasteboard.string(forType: .string) == "sí")
        #expect(f.store.selection == .session(f.session.id))
        #expect(f.store.alert?.title == "La sesión tiene algo a medio escribir en la terminal")
        // Lo borrás y va como siempre.
        terminal.sendInput([0x15])
        #expect(reply() == .typed)
        #expect(await waitUntil { sent().last == 13 })
        #expect(sent() == Array("no borres ".utf8) + [0x15] + Array("sí".utf8) + [13])
    }

    @Test("Mirar la charla entera (⌃O) y cerrarla con «q» no deja nada escrito: la respuesta va")
    func sendsAfterReading() async throws {
        let f = try ReplyFixture()
        let (terminal, sent) = try f.launch()
        for key in [[0x0F], Array("q".utf8)] { terminal.sendInput(key[...]) }
        let outcome = ReplySender.send("sí", sessionId: f.session.id, store: f.store, pasteboard: f.pasteboard, submitDelay: 0, activateApp: {})
        #expect(outcome == .typed)
        #expect(await waitUntil { sent().last == 13 })
        #expect(f.store.alert == nil)
    }

    @Test("Una sesión que ya no existe no hace nada")
    func missingSession() throws {
        let f = try ReplyFixture()
        #expect(ReplySender.send("x", sessionId: UUID(), store: f.store, pasteboard: f.pasteboard, activateApp: {}) == .missing)
        #expect(f.pasteboard.string(forType: .string) == nil)
        #expect(f.store.alert == nil)
    }
}
