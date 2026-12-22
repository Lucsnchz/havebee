import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
@Suite("Respuestas guardadas y mandar a varias", .serialized)
struct ReplyToManyTests {
    private let stock = "Agregá validación de stock"
    private let payments = "Revisá los tests de pagos"
    private let hero = "Cambiá el hero"

    @Test("Se ve a quiénes va: marcadas las que esperan tu turno, sin marcar las que se cortaron, y por qué las otras no")
    func candidates() throws {
        let w = try HomeWorld.busy()
        let candidates = w.store.replyCandidates
        #expect(candidates.filter { $0.gate == .open }.map(\.item.session.name) == ["Reporte de ventas", stock, payments, hero])
        #expect(candidates.filter { $0.gate != .open }.map(\.gate) == [.permission, .working, .working, .paused])
        #expect(ReplyToManySheet.preselected(candidates) == [w.id(stock), w.id(payments), w.id(hero)])
        // Las cerradas y las terminales no aparecen.
        #expect(!candidates.contains { ["Claude 1", "Terminal 1", "Geocodificar direcciones viejas de clientes"].contains($0.item.session.name) })
    }

    @Test("Manda el mismo texto a cada una, sin cambiarte de pantalla; la que en ese momento pide permiso no lo recibe y se dice")
    func sends() async throws {
        let w = try HomeWorld.busy()
        let sent = [stock, payments, hero].map(w.record)
        let replies = w.store.homeReplies
        replies.showsMany = true
        #expect(w.store.isBusyForRestart)
        replies.manyText = "Dale, seguí."
        w.set(hero, .attention, notice: "Pide permiso para Bash: npm publish")
        w.store.sendToMany([stock, payments, hero].map(w.id))
        #expect(await waitUntil { sent[0]().last == 13 && sent[1]().last == 13 })
        for bytes in sent.prefix(2) { #expect(bytes() == Array("Dale, seguí.".utf8) + [13]) }
        #expect(sent[2]().isEmpty)
        #expect(w.runtime(stock).status == .working && w.runtime(payments).status == .working)
        #expect(!replies.showsMany && replies.manyText.isEmpty)
        #expect(w.store.undoAction?.message == "Tu respuesta fue a 2 sesiones. No la recibió «Cambiá el hero».")
        #expect(w.store.selection == nil && w.store.alert == nil)
    }

    @Test("Si ninguna la puede recibir, la hoja queda abierta con el texto; cerrarla tampoco lo borra")
    func keepsText() throws {
        let w = try HomeWorld.busy()
        let replies = w.store.homeReplies
        replies.showsMany = true
        replies.manyText = "Dale"
        w.set(stock, .paused)
        w.store.sendToMany([w.id(stock)])
        w.store.sendToMany([])
        #expect(replies.showsMany && replies.manyText == "Dale" && w.store.undoAction == nil)
        replies.showsMany = false
        #expect(replies.manyText == "Dale")
    }

    @Test("Las guardadas quedan en los ajustes de la app, también si las borrás todas")
    func persistence() {
        let settings = SnapshotDefaults()
        var replies = HomeReplies(defaults: settings.defaults)
        #expect(replies.saved.items == SavedReplies.starters)
        #expect(settings.defaults.object(forKey: HomeReplies.savedKey) == nil)
        replies.saved.add("Probalo en iPhone")
        replies.saved.remove("Dale, seguí.")
        replies = HomeReplies(defaults: settings.defaults)
        #expect(replies.saved.items.first == "Probalo en iPhone" && !replies.saved.items.contains("Dale, seguí."))
        for item in replies.saved.items { replies.saved.remove(item) }
        #expect(HomeReplies(defaults: settings.defaults).saved.items.isEmpty)
    }

    @Test("Elegir una guardada se puede deshacer: ⌘Z la saca y queda lo que habías escrito")
    func undoPick() async throws {
        let w = try HomeWorld.busy()
        let bench = try await HomeBench(w)
        try await bench.openReply(2)
        try await bench.type("hola")
        let field = try #require(bench.window.firstResponder as? NSTextView)
        w.store.homeReplies.text = SavedReplies.insert("Dale, seguí.", into: w.store.homeReplies.text)
        #expect(await waitUntil { field.string == "hola\nDale, seguí." })
        #expect(field.selectedRange() == NSRange(location: 17, length: 0))
        try await bench.pause()
        try #require(field.undoManager).undo()
        #expect(field.string == "hola")
        #expect(await waitUntil { w.store.homeReplies.text == "hola" })
        try #require(field.undoManager).redo()
        #expect(field.string == "hola\nDale, seguí.")
        // Lo que escribís después es otro paso.
        try await bench.type(" ya")
        try #require(field.undoManager).undo()
        #expect(field.string == "hola\nDale, seguí.")
    }

    @Test("El campo no corrige ni completa lo que escribís: van comandos")
    func verbatim() async throws {
        let w = try HomeWorld.busy()
        let bench = try await HomeBench(w)
        try await bench.openReply(2)
        let field = try #require(bench.window.firstResponder as? NSTextView)
        #expect(!field.isAutomaticSpellingCorrectionEnabled && !field.isAutomaticTextCompletionEnabled && !field.isAutomaticTextReplacementEnabled)
        #expect(!field.isAutomaticQuoteSubstitutionEnabled && !field.isAutomaticDashSubstitutionEnabled)
        #expect(field.inlinePredictionType == .no)
        // El corrector ya no figura entre los controles que corren mientras escribís.
        #expect(field.enabledTextCheckingTypes & NSTextCheckingResult.CheckingType.correction.rawValue == 0)
    }

    @Test("«Responder a varias» está una sola vez, y solo si hay más de una que pueda recibir")
    func offered() async throws {
        let w = try HomeWorld.busy()
        let bench = try await HomeBench(w)
        try await bench.picture("inicio-varias-1920")
        // Al lado de «Tu turno (3)».
        try await bench.click(910, 120)
        #expect(await waitUntil { w.store.homeReplies.showsMany })
        w.store.homeReplies.showsMany = false
        for name in ["Reporte de ventas", stock, payments] { w.set(name, .working) }
        try await bench.pause(200)
        // Queda una sola: el botón ya no está.
        for x in stride(from: CGFloat(60), to: 1800, by: 40) { try await bench.click(x, 120) }
        #expect(!w.store.homeReplies.showsMany)
        // Salvo que hayas dejado algo escrito ahí: tenés que poder mandarlo o borrarlo.
        w.store.homeReplies.manyText = "Dale"
        try await bench.pause(200)
        for x in stride(from: CGFloat(60), to: 1800, by: 40) where !w.store.homeReplies.showsMany { try await bench.click(x, 120) }
        #expect(w.store.homeReplies.showsMany)
    }

    @Test("Desplegada en una sola columna, los botones van en dos renglones y Enviar sigue a mano")
    func narrow() async throws {
        let w = try HomeWorld.busy()
        let bench = try await HomeBench(w, size: CGSize(width: 684, height: 900))
        w.store.openHomeReply(w.id("Reporte de ventas"))
        #expect(await waitUntil { bench.isWriting })
        try await bench.type("dale")
        try await bench.picture("inicio-responder-700")
        #expect(w.store.homeReplies.text == "dale")
    }

    @Test("Lo que quedó escrito en «Responder a varias» cuenta como texto sin mandar, también con la hoja cerrada")
    func unsentText() throws {
        let w = try HomeWorld([HomeWorld.Entry(project: "a", session: "Uno", reply: "Listo.")])
        w.set("Uno", .waiting)
        w.store.homeReplies.manyText = "  \n"
        #expect(!w.store.isBusyForRestart)
        w.store.homeReplies.manyText = "Dale, seguí."
        #expect(!w.store.homeReplies.showsMany && w.store.isBusyForRestart)
        #expect(w.store.restartSummary().unsent == ["Responder a varias"])
        #expect(w.store.restartSummary().lines.last?.text == "Se pierde lo que escribiste sin enviar en «Responder a varias».")
        #expect(HiveAppDelegate.terminateReply(store: w.store, restart: .whenCalm) { _ in true } == .terminateCancel)
        w.store.homeReplies.manyText = ""
        #expect(w.store.restartSummary() == RestartSummary() && !w.store.isBusyForRestart)
    }

    @Test("Sin sesiones en el Inicio, lo que quedó escrito ahí se puede ver y borrar; sin proyectos no hay dónde, y no cuenta")
    func unsentTextWithoutSessions() async throws {
        let w = try HomeWorld([HomeWorld.Entry(project: "a", session: "Uno", reply: "Listo.")])
        w.set("Uno", .waiting)
        w.store.homeReplies.manyText = "Dale, seguí."
        w.store.archive(w.id("Uno"))
        #expect(w.groups.isEmpty && w.store.restartSummary().unsent == ["Responder a varias"])
        let bench = try await HomeBench(w)
        try await bench.picture("inicio-vacio-con-texto-1920")
        try await bench.click(285, 189)
        #expect(await waitUntil { w.store.homeReplies.showsMany })
        w.store.homeReplies.showsMany = false

        let project = try #require(w.store.repoProjects.first)
        #expect(await w.store.performRemove(.project(project.id)))
        #expect(w.store.repoProjects.isEmpty && w.store.restartSummary() == RestartSummary() && !w.store.isBusyForRestart)
    }

    @Test("La hoja y la lista de guardadas")
    func snapshots() async throws {
        let w = try HomeWorld.busy()
        w.store.homeReplies.manyText = "Dale, seguí."
        let sheet = await Snapshot.render(ReplyToManySheet().environment(w.store), size: CGSize(width: 520, height: 720), name: "responder-a-varias",
                                          defaults: SnapshotDefaults().defaults)
        let list = await Snapshot.render(SavedRepliesList(text: .constant("Probalo en iPhone y avisame")) {}.environment(w.store),
                                         size: CGSize(width: 360, height: 260), name: "respuestas-guardadas", defaults: SnapshotDefaults().defaults)
        for rep in sheet + list { #expect(Snapshot.distinctColors(rep) > 3) }
    }
}
