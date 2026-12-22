import AppKit
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
@Suite("Riel: el nombre al pasar el mouse", .serialized)
struct RailLabelTests {
    @Test("Aparece enseguida en cada ícono, también en el Inicio y en «Terminales»")
    func appears() async throws {
        let b = try await RailBench(DailyWorld())
        #expect(b.rail.label == nil)
        for name in ["Inicio", "pagos", "tienda", "facturador", b.daily.store.projects.first(where: \.isScratch)!.name] {
            try await b.hover(b.point(name))
            #expect(b.rail.label?.item == b.item(name), "\(name)")
            #expect(b.rail.label?.frame == b.rail.rows[b.item(name)]?.frame, "\(name)")
        }
        try await b.leave()
        #expect(b.rail.label == nil)
    }

    @Test("Pasa de un ícono al otro sin apagarse en el hueco ni en el divisor; quieto en un hueco no aparece")
    func noFlicker() async throws {
        let b = try await RailBench(DailyWorld())
        // Entrando por el costado, justo entre dos íconos: nada.
        let first = try #require(b.rail.rows[b.item("tienda")]).frame, second = try #require(b.rail.rows[b.item("bevo")]).frame
        try await b.hover(b.at(36, (first.maxY + second.minY) / 2))
        #expect(b.rail.label == nil)

        let from = try #require(b.rail.rows[.home]).frame.midY, to = second.midY
        var seen: [RailModel.Item] = []
        for y in stride(from: from, through: to, by: 3) {
            b.rail.hover(CGPoint(x: 36, y: y))
            let item = try #require(b.rail.label?.item, "se apagó en \(y)")
            if seen.last != item { seen.append(item) }
        }
        #expect(seen == ["Inicio", "pagos", "plagas", "tienda", "bevo"].map(b.item))
    }

    @Test("No tapa clics: lo que hay debajo los recibe igual")
    func clicksGoThrough() async throws {
        let daily = try DailyWorld()
        daily.store.select(.project(daily.id("tienda")))
        let b = try await RailBench(daily)
        let frame = try #require(b.rail.rows[b.item("pagos")]).frame
        // Justo encima del cartelito, y en el riel mismo.
        let points = [b.at(frame.maxX + 40, frame.midY), b.at(frame.midX, frame.midY)]
        let before = points.map { b.host.hitTest($0) }
        try await b.hover(b.point("pagos"))
        try await b.pause(200)
        #expect(b.rail.label != nil)
        #expect(points.map { b.host.hitTest($0) } == before)
        try await b.click(b.point("pagos"))
        #expect(b.daily.store.currentProjectId == b.daily.id("pagos"))
    }

    @Test("No queda pegado: se va al salir, al cambiar de ventana o de aplicación y al abrir un menú; vuelve al mover el puntero", arguments: [
        NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification, NSMenu.didBeginTrackingNotification,
    ])
    func goesAway(notification: Notification.Name) async throws {
        let b = try await RailBench(DailyWorld())
        try await b.hover(b.point("bevo"))
        #expect(b.rail.label != nil)
        // Con su objeto de verdad: el sistema también los escucha, y sin una ventana se cae.
        let sender: AnyObject = switch notification {
        case NSWindow.didResignKeyNotification: b.window
        case NSMenu.didBeginTrackingNotification: NSMenu()
        default: NSApplication.shared
        }
        NotificationCenter.default.post(name: notification, object: sender)
        #expect(await waitUntil { b.rail.label == nil })
        try await b.hover(b.point("bevo", along: 0.6))
        #expect(b.rail.label?.item == b.item("bevo"))
    }

    @Test("Al tocar un proyecto se va, para no taparte lo que abriste; vuelve al pasar por otro")
    func hidesAfterClick() async throws {
        let b = try await RailBench(DailyWorld())
        try await b.hover(b.point("bevo"))
        try await b.click(b.point("bevo"))
        #expect(b.rail.label == nil && b.daily.store.currentProjectId == b.daily.id("bevo"))
        try await b.hover(b.point("bevo", along: 0.7))
        #expect(b.rail.label == nil)
        try await b.hover(b.point("landing"))
        #expect(b.rail.label?.item == b.item("landing"))
        try await b.hover(b.point("bevo"))
        #expect(b.rail.label?.item == b.item("bevo"))
    }

    @Test("Con la lista desplazada, cuenta solo lo que se ve; si se mueve debajo del puntero quieto, cambia de nombre")
    func scrolledList() {
        let rail = RailModel(), hidden = UUID(), first = UUID(), second = UUID()
        rail.showList(CGRect(x: 0, y: 90, width: 72, height: 200))
        rail.place(.home, CGRect(x: 0, y: 12, width: 72, height: 56), isListed: false)
        rail.place(.project(hidden), CGRect(x: 0, y: 30, width: 72, height: 56), isListed: true)
        rail.place(.project(first), CGRect(x: 0, y: 94, width: 72, height: 56), isListed: true)
        rail.place(.project(second), CGRect(x: 0, y: 158, width: 72, height: 56), isListed: true)
        rail.hover(CGPoint(x: 36, y: 50))
        #expect(rail.label?.item == .home)
        rail.hover(CGPoint(x: 36, y: 120))
        #expect(rail.label?.item == .project(first))
        for (id, y) in [(first, 30.0), (second, 94)] { rail.place(.project(id), CGRect(x: 0, y: y, width: 72, height: 56), isListed: true) }
        #expect(rail.label?.item == .project(second))
        rail.remove(.project(second))
        #expect(rail.label == nil)
    }

    @Test("Capturas a 1920, en claro y en oscuro")
    func pictures() async throws {
        let daily = try DailyWorld()
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, ""), (.aqua, "-claro")] {
            await SharedMouse.take()
            defer { SharedMouse.release() }
            let window = try await WindowBench(daily, appearance: appearance)
            try await window.hover(NSPoint(x: 36, y: window.host.bounds.height - 160))
            try await window.pause(250)
            try window.snapshot("diseno-08-nombre\(suffix)")
        }
    }
}
