import AppKit
import Foundation
@testable import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
@Suite("Trabajo de noche: la pantalla")
struct NightViewTests {
    private static let started = Snapshot.now.addingTimeInterval(-9 * 3600)

    /// Una noche con de todo, vista a la mañana siguiente.
    private func world(_ phases: [Errand.Phase]) throws -> HomeWorld {
        let w = try HomeWorld.busy()
        let projects = w.store.repoProjects
        let prompts = ["Agregá pruebas al carrito", "Actualizá las dependencias y arreglá lo que se rompa", "Pasá los reportes a la cola",
                       "Ordená los estilos del panel", "Traducí los correos al inglés", "Sacá el código que no se usa"]
        w.store.night.errands = phases.enumerated().map { index, phase in
            var errand = Errand(projectId: projects[index % projects.count].id, kind: [.claude, .codex, .claude, .grok][index % 4],
                                start: SessionStart(prompt: prompts[index % prompts.count], permissions: .auto))
            errand.phase = phase
            if phase != .waiting {
                errand.sessionId = projects[index % projects.count].allSessions.first?.id
                errand.baseCommit = "abc"
                errand.worked = Double(index + 1) * 740
            }
            switch phase {
            case .done, .tooLong: errand.changes = .init(files: index * 3 + 1, added: 120 + index, removed: 30)
            case .permission: errand.note = "Pide permiso para Bash: npm publish"
            case .question:
                errand.note = "¿Subo también la versión de Node?"
                errand.changes = .init(files: 2, added: 14, removed: 3)
            case .failed: errand.note = "No terminó la preparación de su rama"
            case .paused: errand.until = Snapshot.now.addingTimeInterval(4000)
            default: break
            }
            return errand
        }
        return w
    }

    private func home(_ w: HomeWorld, _ name: String) async {
        let reps = await Snapshot.render(EmptyDetailView().environment(w.store), size: CGSize(width: 1300, height: 760), name: name, defaults: w.world.defaults)
        for rep in reps { #expect(Snapshot.distinctColors(rep) > 6) }
    }

    @Test("En el Inicio: el botón sin tareas, la lista lista para empezar, en curso y lo de anoche")
    func homePanel() async throws {
        await home(try HomeWorld.busy(), "noche-inicio-boton")
        await home(try world([.waiting, .waiting, .waiting]), "noche-inicio-lista")
        let working = try world([.done, .working, .waiting, .waiting])
        working.store.night.begin(now: Snapshot.now.addingTimeInterval(-1800))
        await home(working, "noche-inicio-en-curso")
        let morning = try world([.done, .question, .permission, .tooLong, .failed, .waiting])
        morning.store.night.begin(now: Self.started)
        morning.store.night.pause(now: Snapshot.now.addingTimeInterval(-3600))
        await home(morning, "noche-inicio-anoche")
    }

    @Test("La hoja: vacía, con tareas y los límites, y escribir una")
    func sheet() async throws {
        func render(_ w: HomeWorld, _ view: some View, _ height: CGFloat, _ name: String) async {
            let reps = await Snapshot.render(view.environment(w.store), size: CGSize(width: 640, height: height), name: name, defaults: w.world.defaults)
            for rep in reps { #expect(Snapshot.distinctColors(rep) > 6) }
        }
        await render(try HomeWorld.busy(), NightSheet(), 380, "noche-hoja-vacia")
        await render(try world([.done, .working, .waiting, .waiting, .paused]), NightSheet(showsOptions: true), 660, "noche-hoja-lista")
        let w = try world([.waiting])
        await render(w, NightSheet(editing: w.store.night.errands[0]), 620, "noche-hoja-tarea")
    }

    @Test("Avisa qué IAs van a preguntar si confiás en la carpeta: las de las tareas sin empezar y quien las revisa")
    func trust() async throws {
        let w = try world([.done, .waiting])
        let project = w.store.night.errands[1].projectId
        #expect(FolderTrustNotice.pairs(w.store.night.waiting, store: w.store) == [.init(kind: .codex, project: project)])
        w.store.setReviews(true, project: project)
        #expect(FolderTrustNotice.pairs(w.store.night.waiting, store: w.store) == [.init(kind: .codex, project: project), .init(kind: .claude, project: project)])

        func render(_ name: String) async -> [Data?] {
            var images: [Data?] = []
            let views: [(AnyView, CGFloat, String)] = [
                (AnyView(NightSheet()), 480, "hoja"), (AnyView(NightSheet(editing: w.store.night.errands[1])), 780, "tarea"),
                (AnyView(RaceSheet(target: .new)), 780, "carrera"), (AnyView(ReviewSection(project: w.store.project(project)!).padding(20)), 260, "revisor")]
            for (view, height, place) in views {
                images += await Snapshot.render(view.environment(w.store), size: CGSize(width: 640, height: height), name: "confianza-\(place)-\(name)", defaults: w.world.defaults).map(\.tiffRepresentation)
            }
            return images
        }
        let before = await render("sin")
        w.world.dir.write("claude/.claude.json", #"{"projects": {}}"#)
        w.world.dir.write("codex/config.toml", "")
        let after = await render("con")
        #expect(before.count == after.count && zip(before, after).allSatisfy { $0 != $1 })
    }

    @Test("Los textos dicen qué pasa ahora, y «Lo de anoche» recién al otro día")
    func texts() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Argentina/Buenos_Aires"))
        let evening = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 23)))
        func texts(_ night: NightShift, hours: Double = 0) -> NightTexts { NightTexts(night: night, now: evening + hours * 3600, calendar: calendar) }
        var night = NightShift()
        #expect(texts(night).status == "No hay tareas en la lista.")
        night.errands = (1...3).map { Errand(projectId: UUID(), kind: .claude, start: SessionStart(prompt: "Tarea \($0)")) }
        #expect(texts(night).status == "3 tareas listas para empezar" && texts(night).title == "Trabajo de noche")
        night.begin(now: evening)
        _ = night.step(.init(now: evening, isPlugged: false, budgets: [.claude: .init(weekly: 30)]))
        #expect(texts(night).status == "En espera: enchufá la Mac para que empiece.")
        _ = night.step(.init(now: evening, budgets: [.claude: .init(weekly: 30)]))
        #expect(texts(night).status == "Haciendo la 1 de 3")
        night.errands[0].phase = .done
        night.errands[0].changes = .init(files: 1, added: 3, removed: 0)
        night.errands[0].worked = 3900
        _ = night.step(.init(now: evening + 60, budgets: [.claude: .init(weekly: 81)]))
        #expect(texts(night).status == "1 hecha · 2 sin empezar. No empezó más porque llegaste al 80 % del límite semanal.")
        #expect(texts(night).usage == "Límite semanal usado: 51 % de Claude.")
        #expect(texts(night).title == "Trabajo de noche" && texts(night, hours: 8).title == "Lo de anoche" && texts(night, hours: 60).title == "Trabajo de noche")
        #expect(texts(night).errands.detail(night.errands[0]) == "Listo · 1 archivo, +3 −0 · 1 h 5 min")
    }

    @Test("Arrastrar no mueve las que ya empezaron, y limpiar deja las que faltan")
    func order() throws {
        let w = try world([.done, .waiting, .waiting, .waiting])
        let ids = w.store.night.errands.map(\.id)
        w.store.moveErrands(from: [3], to: 1)
        #expect(w.store.night.errands.map(\.id) == [ids[0], ids[3], ids[1], ids[2]])
        w.store.moveErrands(from: [0], to: 4)
        #expect(w.store.night.errands.map(\.id) == [ids[0], ids[3], ids[1], ids[2]])
        w.store.moveErrand(ids[2], to: ids[3])
        #expect(w.store.night.errands.map(\.id) == [ids[0], ids[2], ids[3], ids[1]])
        w.store.clearFinishedErrands()
        #expect(w.store.night.errands.map(\.id) == [ids[2], ids[3], ids[1]])
    }
}
