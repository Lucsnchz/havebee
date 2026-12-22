import AppKit
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
@Suite("Riel: arrastrar un proyecto", .serialized)
struct RailDragTests {
    static let start = "pagos plagas tienda bevo landing facturador"

    private func pinned(_ b: RailBench) -> String {
        b.daily.store.visibleProjects.filter { $0.group == .pinned }.map(\.project.name).joined(separator: " ")
    }

    @Test("Entre los fijados lo fija en ese lugar, también uno apagado", arguments: [("facturador", 0.1), ("bevo", 0.1)])
    func pins(name: String, along: Double) async throws {
        let b = try await RailBench(DailyWorld())
        #expect(b.order == Self.start && pinned(b) == "pagos plagas")
        let to = try b.point("plagas", along: along)
        try await b.press(b.point(name), moveTo: to, steps: 20)
        // Mientras tanto se ve dónde queda, y no se guardó nada.
        #expect(b.rail.drag?.slot == .init(pinned: true, index: 1) && pinned(b) == "pagos plagas")
        try await b.pause(250)
        #expect(b.order.hasPrefix("pagos \(name) plagas"), "\(b.order)")
        try b.mouse(.leftMouseUp, to)
        try await b.settle()
        #expect(pinned(b) == "pagos \(name) plagas" && b.rail.drag == nil)
        #expect(b.daily.store.selection == .session(b.daily.id(DailyWorld.working)))
    }

    @Test("Sacarlo de los fijados lo desfija: vuelve al grupo que le toca por su uso")
    func unpins() async throws {
        let b = try await RailBench(DailyWorld())
        try await b.press(b.point("pagos"), moveTo: b.point("bevo", along: 0.6), steps: 20)
        #expect(b.rail.drag?.slot == .init(pinned: false, index: 2))
        try b.mouse(.leftMouseUp, b.at(36, 390))
        try await b.settle()
        #expect(pinned(b) == "plagas" && b.daily.store.project(b.daily.id("pagos"))?.pinned == false)
        #expect(b.order == "plagas tienda bevo pagos landing facturador", "\(b.order)")
    }

    @Test("Uno activo no pasa a los apagados: queda último de los activos, y dentro de su grupo se ordena")
    func staysInGroup() async throws {
        let b = try await RailBench(DailyWorld())
        let bottom = try b.point("facturador", along: 0.9)
        try await b.press(b.point("tienda"), moveTo: bottom, steps: 20)
        try b.mouse(.leftMouseUp, bottom)
        try await b.settle()
        #expect(b.order == "pagos plagas bevo landing tienda facturador" && pinned(b) == "pagos plagas")
    }

    @Test("Soltar afuera no cambia nada, y mientras tanto se ve en su lugar")
    func dropOutside() async throws {
        let b = try await RailBench(DailyWorld())
        let state = b.daily.store.projects
        try await b.press(b.point("bevo"), moveTo: b.point("pagos"), steps: 20)
        #expect(b.rail.drag?.slot.pinned == true)
        for x in stride(from: 60.0, through: 400, by: 40) { try b.mouse(.leftMouseDragged, b.at(x, 200)) }
        try await b.pause()
        #expect(b.rail.drag?.isOutside == true && b.rail.drag?.slot == b.rail.drag?.home)
        try b.mouse(.leftMouseUp, b.at(400, 300))
        try await b.settle()
        #expect(b.daily.store.projects == state && b.order == Self.start && b.rail.drag == nil)
        #expect(b.daily.store.selection == .session(b.daily.id(DailyWorld.working)))
    }

    @Test("Por arriba y por abajo de la ventana también es afuera", arguments: [("bevo", -10.0), ("bevo", 900.0), ("pagos", 900.0)])
    func dropAboveOrBelow(name: String, y: Double) async throws {
        let b = try await RailBench(DailyWorld()), state = b.daily.store.projects
        try await b.press(b.point(name), moveTo: b.at(36, y), steps: 20)
        #expect(b.rail.drag?.isOutside == true && b.rail.drag?.slot == b.rail.drag?.home)
        try b.mouse(.leftMouseUp, b.at(36, y))
        try await b.settle()
        #expect(b.daily.store.projects == state && b.order == Self.start)
        #expect(b.daily.store.selection == .session(b.daily.id(DailyWorld.working)))
    }

    @Test("Escape cancela aunque sigas moviendo, no llega a la terminal, y la próxima vez vuelve a andar")
    func escape() async throws {
        let b = try await RailBench(DailyWorld())
        let state = b.daily.store.projects
        let anchor = try #require(b.rail.anchor as? RailAnchor.AnchorView)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: b.window.windowNumber, context: nil, characters: "\u{1b}",
                                                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(!anchor.handle(key)) // sin arrastrar, sigue hasta la terminal
        try await b.press(b.point("facturador"), moveTo: b.point("plagas"), steps: 20)
        #expect(b.rail.drag != nil && anchor.handle(key) && b.rail.drag == nil)
        try b.mouse(.leftMouseDragged, b.at(36, 130))
        try await b.pause()
        #expect(b.rail.drag == nil && anchor.handle(key))
        try b.mouse(.leftMouseUp, b.at(36, 130))
        try await b.settle()
        #expect(b.daily.store.projects == state && b.order == Self.start && !anchor.handle(key))

        try await b.press(b.point("facturador"), moveTo: b.at(36, 60), steps: 20)
        try b.mouse(.leftMouseUp, b.at(36, 60))
        try await b.settle()
        #expect(pinned(b) == "facturador pagos plagas")
    }

    @Test("Sin ninguno fijado aparece «Fijar acá» mientras arrastrás, y soltarlo ahí lo fija")
    func firstPin() async throws {
        let daily = try DailyWorld()
        for name in ["pagos", "plagas"] { daily.store.setPinned(false, project: daily.id(name)) }
        let b = try await RailBench(daily)
        let first = try #require(b.daily.store.visibleProjects.first?.project.name)
        let frame = try #require(b.rail.rows[b.item(first)]).frame
        try await b.press(b.point("bevo"), moveTo: b.point("bevo", along: 0.95), steps: 10)
        try await b.pause(300)
        // Los demás se corren y le dejan el lugar.
        #expect(b.rail.rows[b.item(first)]?.frame.minY == frame.minY + 73)
        try b.mouse(.leftMouseDragged, b.at(36, frame.midY))
        try await b.pause()
        #expect(b.rail.drag?.slot == .init(pinned: true, index: 0))
        try b.mouse(.leftMouseUp, b.at(36, frame.midY))
        try await b.settle()
        #expect(pinned(b) == "bevo" && b.order.hasPrefix("bevo "))
    }

    @Test("Moverlo menos de medio lugar es un clic: ni lo fija ni lo mueve, también sin ninguno fijado", arguments: [false, true])
    func shakyClicks(pinned: Bool) async throws {
        let daily = try DailyWorld()
        if !pinned { for name in ["pagos", "plagas"] { daily.store.setPinned(false, project: daily.id(name)) } }
        let b = try await RailBench(daily), state = b.daily.store.projects, order = b.order
        for name in pinned ? ["plagas", "tienda"] : ["plagas", "pagos", "tienda"] {
            for distance in [-20.0, -12, 11, 14] {
                b.daily.store.select(nil)
                let from = try b.point(name), to = NSPoint(x: from.x, y: from.y - distance)
                try await b.press(from, moveTo: to, steps: 4)
                try b.mouse(.leftMouseUp, to)
                try await b.settle()
                #expect(b.order == order && b.daily.store.currentProjectId == b.daily.id(name), "\(name) \(distance): \(b.order)")
            }
        }
        #expect(b.daily.store.projects.map(\.pinned) == state.map(\.pinned) && b.daily.store.projects.map(\.id) == state.map(\.id))
    }

    @Test("Sobre los activos nunca queda fijado: ni uno apagado que soltás ahí, ni un fijado que sacás hasta el primero")
    func overActives() async throws {
        let b = try await RailBench(DailyWorld())
        for name in ["bevo", "tienda"] {
            try await b.press(b.point("facturador"), moveTo: b.point(name), steps: 20)
            try b.mouse(.leftMouseUp, b.point(name))
            try await b.settle()
            #expect(b.order == Self.start && pinned(b) == "pagos plagas", "\(name): \(b.order)")
        }
        let tienda = try b.point("tienda")
        try await b.press(b.point("pagos"), moveTo: tienda, steps: 20)
        try b.mouse(.leftMouseUp, tienda)
        try await b.settle()
        #expect(b.order == "plagas tienda pagos bevo landing facturador" && pinned(b) == "plagas", "\(b.order)")
    }

    @Test("El clic abre el proyecto, con el pulso tembloroso también; «Terminales» no se arrastra", arguments: [0, 4, 8, 14])
    func clicks(distance: CGFloat) async throws {
        let b = try await RailBench(DailyWorld())
        let state = b.daily.store.projects.map(\.id), from = try b.point("bevo")
        let to = NSPoint(x: from.x + distance * 0.6, y: from.y - distance * 0.8)
        try await b.press(from, moveTo: to, steps: 4)
        try b.mouse(.leftMouseUp, to)
        try await b.settle()
        #expect(b.daily.store.currentProjectId == b.daily.id("bevo") && b.daily.store.projects.map(\.id) == state)

        let scratch = try #require(b.daily.store.projects.first { $0.isScratch })
        try await b.press(b.point(scratch.name), moveTo: b.point("pagos"), steps: 10)
        #expect(b.rail.drag == nil)
        try b.mouse(.leftMouseUp, b.point("pagos"))
    }

    @Test("Con muchos proyectos, contra el borde la lista avanza sola")
    func edgeScroll() async throws {
        let b = try await RailBench(DailyWorld(), height: 470)
        let scroll = try #require(b.rail.anchor?.enclosingScrollView)
        let bottom = b.at(36, scroll.convert(scroll.bounds, to: nil).height + 70)
        // Hasta el último lugar de los activos.
        try await b.press(b.point("tienda"), moveTo: bottom, steps: 10)
        #expect(await waitUntil { b.rail.drag?.slot == .init(pinned: false, index: 2) })
        #expect(scroll.contentView.bounds.minY > 0)
        try b.mouse(.leftMouseUp, bottom)
        try await b.settle()
        #expect(b.order == "pagos plagas bevo landing tienda facturador")
    }

    @Test("Si mientras arrastrás se quita ese proyecto, no pasa nada; si cambian los demás, sigue")
    func changesMeanwhile() async throws {
        let b = try await RailBench(DailyWorld())
        try await b.press(b.point("bevo"), moveTo: b.point("plagas"), steps: 20)
        b.daily.store.setPinned(false, project: b.daily.id("pagos"))
        #expect(await waitUntil { b.rail.drag?.places.filter(\.slot.pinned).count == 2 })
        #expect(b.rail.drag?.slot.pinned == true)
        b.daily.store.projects.removeAll { $0.id == b.daily.id("bevo") }
        #expect(await waitUntil { b.rail.drag == nil })
        try b.mouse(.leftMouseUp, b.at(36, 180))
        try await b.settle()
        #expect(pinned(b) == "plagas")
    }

    @Test("El orden no queda quieto si el arrastre termina con el puntero afuera (al costado, abajo o arriba), tampoco si se quitó el proyecto",
          arguments: [CGPoint(x: 400, y: 300), CGPoint(x: 36, y: 900), CGPoint(x: 36, y: -40)], [false, true])
    func releasesOrder(at end: CGPoint, removed: Bool) async throws {
        let b = try await RailBench(DailyWorld()), end = b.at(end.x, end.y)
        try await b.hover(b.point("bevo"))
        #expect(b.daily.store.heldOrdering != nil)
        try await b.press(b.point("bevo"), moveTo: end, steps: 20)
        try await b.move(end)
        #expect(b.rail.drag?.isOutside == true && b.daily.store.heldOrdering != nil)
        if removed {
            b.daily.store.projects.removeAll { $0.id == b.daily.id("bevo") }
            #expect(await waitUntil { b.rail.drag == nil })
        }
        try b.mouse(.leftMouseUp, end)
        #expect(await waitUntil { b.daily.store.heldOrdering == nil })
    }

    @Test("El nombre no queda encima al arrastrar; en su lugar dice qué va a pasar")
    func label() async throws {
        let b = try await RailBench(DailyWorld())
        try await b.hover(b.point("bevo"))
        #expect(b.rail.label != nil)
        try await b.press(b.point("bevo"), moveTo: b.point("plagas"), steps: 20)
        #expect(b.rail.label == nil)
        let frame = b.rail.dragFrame, plagas = b.host.bounds.height - (try b.point("plagas")).y
        #expect(abs(frame.midY - plagas) < 80 && frame.height == 56)
        try b.mouse(.leftMouseUp, b.at(400, 300))
    }

    @Test("Capturas: fijar, y con ninguno fijado")
    func pictures() async throws {
        for (name, pinned) in [("diseno-09-fijar", true), ("diseno-10-fijar-aca", false)] {
            let daily = try DailyWorld()
            if !pinned { for name in ["pagos", "plagas"] { daily.store.setPinned(false, project: daily.id(name)) } }
            let b = try await RailBench(daily)
            try await b.press(b.point("bevo"), moveTo: pinned ? b.point("plagas", along: 0.3) : b.point("bevo", along: 0.8), steps: 20)
            try await b.pause(300)
            try await b.picture(name)
            try b.mouse(.leftMouseUp, b.at(400, 300))
        }
    }
}
