import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// El panel de historial de verdad, en una ventana, mientras llegan mensajes.
@MainActor
@Suite("Historial: leer mientras el agente trabaja", .serialized)
struct HistoryReadingTests {
    @MainActor private final class Panel {
        let world = TestWorld()
        let store: AppStore
        let session: Session
        let window: NSWindow
        let host: NSView
        let preferences = SnapshotDefaults()
        private var minute = 0.0

        init(messages: Int = 60, dark: Bool = true) throws {
            _ = NSApplication.shared
            HistoryJumpRequest.shared.pending = nil
            session = Session(name: "Validar stock", kind: .claude)
            let project = Project(name: "ecommerce", path: world.home.path, branches: [Branch(name: "main", mode: .main, sessions: [session])])
            try StateStore(file: world.paths.stateFile).save(HiveState(projects: [project]))
            store = world.makeStore()
            // Sin borde y fuera de la pantalla: recibe clics sin aparecerle a nadie.
            window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 420, height: 700), styleMask: [.borderless],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host = NSHostingView(rootView: HistoryPanel(session: session).environment(store).defaultAppStorage(preferences.defaults))
            for _ in 0..<messages { append() }
            window.contentView = host
            window.orderFrontRegardless()
        }

        func close() { window.close() }

        private func append() {
            minute += 1
            let long = Int(minute) % 3 == 0
            store.history.append(HistoryEntry(date: world.now.addingTimeInterval(minute * 60), role: long ? .assistant : .user,
                                              text: long ? String(repeating: "Revisé el pedido y falta validar el stock. ", count: 12) : "Mensaje \(Int(minute))"),
                                 sessionId: session.id, agentName: "Claude Code")
        }

        /// Llegan mensajes y el panel los relee.
        func receive(_ count: Int) async throws {
            try await arrive(count)
            try await settle()
        }

        /// Lo mismo, sin esperar a que la lista se quede quieta.
        func arrive(_ count: Int = 1) async throws {
            for _ in 0..<count { append() }
            let before = documentHeight
            store.historyVersions[session.id, default: 0] += 1
            #expect(await waitUntil { self.documentHeight != before }, "no llegó a la lista")
        }

        func settle() async throws { try await Task.sleep(nanoseconds: 400_000_000) }

        var scroll: NSScrollView? {
            func find(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView, scroll.documentView.map({ $0.frame.height > scroll.frame.height }) == true { return scroll }
                for child in view.subviews { if let found = find(child) { return found } }
                return nil
            }
            return find(host)
        }
        var documentHeight: CGFloat { scroll?.documentView?.frame.height ?? 0 }
        var top: CGFloat { scroll?.contentView.bounds.minY ?? 0 }
        var distanceToEnd: CGFloat { scroll.map { ($0.documentView?.frame.height ?? 0) - $0.contentView.bounds.maxY } ?? .infinity }

        /// Lleva la lista a `y` como lo haría el trackpad: con los avisos que AppKit manda mientras dura.
        func scrollTo(_ y: CGFloat) async throws {
            let scroll = try #require(scroll)
            let center = NotificationCenter.default
            center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            let start = top
            for step in 1...6 {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: start + (y - start) * CGFloat(step) / 6))
                scroll.reflectScrolledClipView(scroll.contentView)
                center.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            try await settle()
        }

        /// Pasos de la rueda de un mouse hacia arriba. SwiftUI no mueve su lista con un evento inventado: se
        /// la mueve acá, con el aviso que manda AppKit después de cada paso.
        func wheelUp(_ steps: Int, by points: CGFloat = 50) async throws {
            let scroll = try #require(scroll)
            for _ in 0..<steps {
                NSApp.sendEvent(WheelEvent(5, at: NSPoint(x: host.bounds.midX, y: host.bounds.midY), in: window))
                scroll.contentView.scroll(to: NSPoint(x: 0, y: top - points))
                scroll.reflectScrolledClipView(scroll.contentView)
                NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }

        /// Dónde está, desde arriba, el recuadro miel de la coincidencia elegida.
        var currentMatch: NSRect? {
            guard let rep = Snapshot.bitmap(for: host) else { return nil }
            host.cacheDisplay(in: host.bounds, to: rep)
            let scale = CGFloat(rep.pixelsHigh) / host.bounds.height
            let accent = NSColor(Theme.accent).usingColorSpace(.sRGB)!
            let rows = (Int(120 * scale)..<rep.pixelsHigh).filter {
                guard let color = rep.colorAt(x: rep.pixelsWide / 2, y: $0)?.usingColorSpace(.sRGB) else { return false }
                return abs(color.hueComponent - accent.hueComponent) < 0.03 && color.saturationComponent > 0.5 && color.brightnessComponent > 0.7
            }
            guard let first = rows.first, let last = rows.last, last > first else { return nil }
            return NSRect(x: 0, y: CGFloat(first) / scale, width: host.bounds.width, height: CGFloat(last - first) / scale)
        }

        func snapshot(_ name: String) {
            guard let dir = ProcessInfo.processInfo.environment["HIVE_SNAPSHOTS"], let rep = Snapshot.bitmap(for: host) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }

        /// El menú «Tus pedidos» del encabezado. SwiftUI recién le pone los renglones al abrirlo.
        var promptsMenu: NSPopUpButton? {
            func find(_ view: NSView) -> NSPopUpButton? {
                if let button = view as? NSPopUpButton, button.title == "Tus pedidos" { return button }
                for child in view.subviews { if let found = find(child) { return found } }
                return nil
            }
            return find(host)
        }

        /// Un clic donde aparece «↓ N mensajes nuevos».
        func clickNotice() async throws {
            await SharedMouse.take()
            defer { SharedMouse.release() }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: host.bounds.midX, y: 26), modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                window.sendEvent(try #require(event))
            }
            try await settle()
        }
    }

    @Test("Al final, lo que llega se ve solo")
    func atEnd() async throws {
        let panel = try Panel()
        defer { panel.close() }
        #expect(await waitUntil { panel.documentHeight > 0 && panel.distanceToEnd < 2 })
        for _ in 0..<3 {
            try await panel.receive(1)
            #expect(await waitUntil { panel.distanceToEnd < 2 }, "quedó a \(panel.distanceToEnd)")
        }
    }

    @Test("Leyendo más arriba no salta, y un botón dice cuántos llegaron", arguments: [true, false])
    func reading(dark: Bool) async throws {
        let panel = try Panel(dark: dark)
        defer { panel.close() }
        #expect(await waitUntil { panel.documentHeight > 0 && panel.distanceToEnd < 2 })
        try await panel.settle()
        try await panel.scrollTo(300)
        let place = panel.top
        #expect(panel.distanceToEnd > 1000, "quedó a \(panel.distanceToEnd)")
        // Sin mensajes nuevos no hay botón: un clic ahí no lleva a ningún lado.
        try await panel.clickNotice()
        #expect(abs(panel.top - place) < 2)
        try await panel.receive(1)
        #expect(abs(panel.top - place) < 2, "saltó de \(place) a \(panel.top)")
        try await panel.receive(1)
        #expect(abs(panel.top - place) < 2, "saltó de \(place) a \(panel.top)")
        panel.snapshot("historial-nuevos-\(dark ? "oscuro" : "claro")")
        // El botón lleva al final, y desde ahí lo próximo se ve solo.
        try await panel.clickNotice()
        #expect(await waitUntil { panel.distanceToEnd < 2 }, "quedó a \(panel.distanceToEnd)")
        panel.snapshot("historial-al-final-\(dark ? "oscuro" : "claro")")
        try await panel.receive(1)
        #expect(await waitUntil { panel.distanceToEnd < 2 }, "quedó a \(panel.distanceToEnd)")
    }

    @Test("La rueda del mouse te saca del final también justo cuando llega un mensaje")
    func wheelWhileArriving() async throws {
        let panel = try Panel()
        defer { panel.close() }
        #expect(await waitUntil { panel.documentHeight > 0 && panel.distanceToEnd < 2 })
        try await panel.settle()
        // Durante un cuarto de segundo la lista insiste en ir al final: la rueda se mueve ahí.
        try await panel.arrive()
        try await panel.wheelUp(5)
        #expect(panel.distanceToEnd > 200, "quedó a \(panel.distanceToEnd)")
        let place = panel.top
        try await panel.settle()
        #expect(abs(panel.top - place) < 2, "volvió de \(place) a \(panel.top)")
        // Ya estás leyendo más arriba: lo próximo no la mueve.
        try await panel.receive(1)
        #expect(abs(panel.top - place) < 2, "saltó de \(place) a \(panel.top)")
    }

    @Test("Volver al final a mano también vuelve a acompañar")
    func backByHand() async throws {
        let panel = try Panel()
        defer { panel.close() }
        #expect(await waitUntil { panel.documentHeight > 0 && panel.distanceToEnd < 2 })
        try await panel.settle()
        try await panel.scrollTo(300)
        try await panel.receive(1)
        #expect(panel.distanceToEnd > 1000, "quedó a \(panel.distanceToEnd)")
        // El alto es una estimación hasta que se dibuja cada fila: puede hacer falta más de un empujón.
        for _ in 0..<5 where panel.distanceToEnd >= 1 { try await panel.scrollTo(panel.documentHeight) }
        try await panel.receive(2)
        #expect(await waitUntil { panel.distanceToEnd < 2 }, "quedó a \(panel.distanceToEnd)")
    }

    @Test("Ir a un mensaje lo deja a la vista, también si vas dos veces al mismo; lo que llega no te saca de ahí")
    func jump() async throws {
        let panel = try Panel()
        defer { panel.close() }
        #expect(await waitUntil { panel.documentHeight > 0 && panel.distanceToEnd < 2 })
        #expect(panel.promptsMenu?.isEnabled == true)
        try await panel.settle()
        let target = try #require(panel.store.history.load(panel.session.id).first { $0.text == "Mensaje 20" })
        // Desde el final, y otra vez después de haberse ido a otro lado.
        for place in ["final", "principio"] {
            HistoryJumpRequest.shared.pending = .init(sessionId: panel.session.id, entryId: target.id, query: "Mensaje 20")
            #expect(await waitUntil { HistoryJumpRequest.shared.pending == nil })
            try await panel.settle()
            panel.snapshot("historial-ir-a-\(place)")
            let match = try #require(panel.currentMatch, "desde el \(place) no se ve")
            #expect((200...600).contains(match.midY), "desde el \(place) quedó en \(match)")
            try await panel.receive(1)
            #expect(panel.currentMatch?.midY == match.midY)
            try await panel.scrollTo(0)
            #expect(panel.currentMatch == nil)
        }
    }

    @Test("«Tus pedidos» tiene la hora y una línea de cada uno, y elegir uno pide ir ahí")
    func promptsMenu() throws {
        guard #available(macOS 14.4, *) else { return }
        _ = NSApplication.shared
        let now = Date()
        let entries = [HistoryEntry(date: now.addingTimeInterval(-86_400), role: .user, text: "Agregá la tabla"),
                       HistoryEntry(date: now, role: .assistant, text: "Listo"),
                       HistoryEntry(date: now, role: .user, text: "Validá\nel stock")]
        var opened: [UUID] = []
        let menu = NSHostingMenu(rootView: HistoryPromptItems(prompts: PromptList(entries)) { opened.append($0) })
        menu.update()
        let time = now.formatted(date: .omitted, time: .shortened)
        #expect(menu.items.map(\.title).filter { !$0.isEmpty } == ["Hoy", "\(time)  Validá el stock", "Ayer", "\(time)  Agregá la tabla"])
        let index = try #require(menu.items.firstIndex { $0.title.hasSuffix("Agregá la tabla") })
        for _ in 0..<2 { menu.performActionForItem(at: index) }
        #expect(opened == [entries[0].id, entries[0].id])
    }
}
