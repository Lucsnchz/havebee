import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// Ventana fuera de la pantalla que se comporta como la que estás usando.
private final class ActiveWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// La rueda y los otros botones del mouse sobre la ventana de un test. Los de verdad salen de un CGEvent, que no
/// deja elegir la ventana.
final class MouseEvent: NSEvent {
    var kind = NSEvent.EventType.scrollWheel
    var target: NSWindow?
    var point = NSPoint.zero
    var button = 0
    var delta = CGSize.zero
    var precise = false
    var gesture: NSEvent.Phase = []
    var momentum: NSEvent.Phase = []

    override var type: NSEvent.EventType { kind }
    override var buttonNumber: Int { button }
    override var clickCount: Int { 1 }
    override var eventNumber: Int { 0 }
    override var pressure: Float { 1 }
    override var window: NSWindow? { target }
    override var windowNumber: Int { target?.windowNumber ?? 0 }
    override var locationInWindow: NSPoint { point }
    override var scrollingDeltaX: CGFloat { delta.width }
    override var scrollingDeltaY: CGFloat { delta.height }
    override var hasPreciseScrollingDeltas: Bool { precise }
    override var phase: NSEvent.Phase { gesture }
    override var momentumPhase: NSEvent.Phase { momentum }
}

/// La barra de pestañas en una ventana, y un mouse que solo existe para ella: los eventos van directo a la
/// ventana del test.
@MainActor
final class TabBarBench {
    private struct Bar: View {
        @Environment(AppStore.self) private var store
        let projectId: UUID
        let strip: TabStripModel

        var body: some View {
            if let project = store.project(projectId) { ProjectTabBar(project: project, strip: strip) }
        }
    }

    let tabs: TabsWorld
    let strip = TabStripModel()
    let window: NSWindow
    let host: NSView

    init(_ tabs: TabsWorld, width: CGFloat = 1300) async throws {
        await SharedMouse.take()
        _ = NSApplication.shared
        self.tabs = tabs
        let size = CGSize(width: width, height: 40)
        host = NSHostingView(rootView: Bar(projectId: tabs.projectId, strip: strip).environment(tabs.store))
        window = ActiveWindow(contentRect: NSRect(origin: NSPoint(x: -9000, y: -9000), size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        #expect(await waitUntil { ProjectTabs.make(tabs.project).tabs.allSatisfy { strip.frames[$0.id] != nil } && scroll != nil })
        try await pause()
    }

    deinit {
        MainActor.assumeIsolated {
            window.close()
            SharedMouse.release()
        }
    }

    var scroll: NSScrollView? { strip.anchor?.enclosingScrollView }
    var offset: CGFloat { scroll?.contentView.bounds.minX ?? 0 }

    func pause(_ milliseconds: Int = 60) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    /// Lo que se ve de la tira, medido desde su comienzo.
    var visible: ClosedRange<CGFloat> {
        guard let anchor = strip.anchor, let clip = scroll?.contentView else { return 0...0 }
        let rect = anchor.convert(clip.bounds, from: clip)
        return rect.minX...rect.maxX
    }

    /// Espera a que las pestañas terminen de acomodarse.
    func settle() async throws {
        var before: [UUID: CGRect]
        repeat {
            before = strip.frames
            try await pause()
        } while strip.frames != before
    }

    /// Con HIVE_SNAPSHOTS guarda cómo se ve ahora, en claro y en oscuro.
    func picture(_ name: String) async throws {
        guard let folder = ProcessInfo.processInfo.environment["HIVE_SNAPSHOTS"] else { return }
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, ""), (.aqua, "-claro")] {
            window.appearance = NSAppearance(named: appearance)
            try await pause(150)
            let rep = try #require(Snapshot.bitmap(for: host))
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)\(suffix).png"))
        }
        window.appearance = nil
    }

    /// Cuánta tinta hay entre dos columnas de la barra: los píxeles que contrastan con su fondo de cerca.
    func ink() throws -> (CGFloat, CGFloat) -> Int {
        let rep = try #require(Snapshot.bitmap(for: host))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / host.bounds.width
        func light(_ x: Int, _ y: Int) -> CGFloat { rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0 }
        return { from, to in
            (Int(from * scale)..<Int(to * scale)).reduce(0) { sum, x in
                // Sin el fondo de la pestaña, que cambia al pasar el puntero: contra el píxel de arriba del texto.
                let ground = light(x, Int(8 * scale))
                return sum + (Int(12 * scale)..<Int(28 * scale)).filter { abs(light(x, $0) - ground) > 0.25 }.count
            }
        }
    }

    /// Un punto de una pestaña, en la ventana. `along`: 0 es su borde izquierdo y 1 el derecho.
    func point(_ name: String, along: CGFloat = 0.4) throws -> NSPoint {
        let frame = try #require(strip.frames[tabs.id(name)])
        let anchor = try #require(strip.anchor)
        return NSPoint(x: anchor.convert(NSPoint(x: frame.minX + frame.width * along, y: 0), to: nil).x, y: 20)
    }

    func mouse(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1) throws {
        window.sendEvent(try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)))
    }

    /// Pasa el puntero por encima (el sistema se lo avisa a la vista, no a la ventana).
    func hover(_ point: NSPoint) async throws {
        for area in host.trackingAreas {
            host.mouseEntered(with: try #require(NSEvent.enterExitEvent(
                with: .mouseEntered, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil)))
        }
        host.mouseMoved(with: try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        try await pause()
    }

    func click(_ point: NSPoint, clicks: Int = 1) async throws {
        for count in 1...clicks {
            try mouse(.leftMouseDown, point, clicks: count)
            try await pause(20)
            try mouse(.leftMouseUp, point, clicks: count)
            try await pause(20)
        }
        try await pause()
    }

    /// Escape. `false`: la tira lo dejó seguir hasta la terminal. (En los tests no hay una ventana activa que lo
    /// reciba, y el orden de los monitores del sistema no es fijo: se le pregunta a la tira.)
    @discardableResult
    func escape() throws -> Bool {
        (strip.anchor as? TabStripAnchor.AnchorView)?.handle(try escapeKey()) ?? false
    }

    func escapeKey() throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    }

    /// La rueda del mouse o el trackpad (`phase`) en un punto de la ventana. Devuelve cuánto corrió la tira.
    func scroll(_ dy: CGFloat, dx: CGFloat = 0, at point: NSPoint, precise: Bool = false, phase: NSEvent.Phase = [],
                momentum: NSEvent.Phase = []) -> CGFloat {
        let event = MouseEvent()
        (event.target, event.point, event.delta, event.precise) = (window, point, CGSize(width: dx, height: dy), precise)
        (event.gesture, event.momentum) = (phase, momentum)
        let before = offset
        if dx == 0, phase.isEmpty, momentum.isEmpty, NSPointInRect(point, scroll?.convert(scroll?.bounds ?? .zero, to: nil) ?? .zero) {
            NSApp.sendEvent(event)
        } else {
            // Lo que la tira deja pasar lo mueve AppKit, y eso no se puede simular: alcanza con que no lo tome.
            _ = (strip.anchor as? TabStripAnchor.AnchorView)?.handle(event)
        }
        return offset - before
    }

    /// Aprieta la rueda en un punto y la suelta en otro (o en el mismo).
    func middleClick(_ down: NSPoint, up: NSPoint? = nil, button: Int = 2) {
        for (type, point) in [(NSEvent.EventType.otherMouseDown, down), (.otherMouseUp, up ?? down)] {
            let event = MouseEvent()
            (event.kind, event.target, event.point, event.button) = (type, window, point, button)
            NSApp.sendEvent(event)
        }
    }

    /// Aprieta, mueve de a poco y no suelta.
    func press(_ from: NSPoint, moveTo to: NSPoint, steps: Int = 10, hold: Int = 0) async throws {
        try mouse(.leftMouseDown, from)
        if hold > 0 { try await pause(hold) }
        for step in 1...steps {
            let part = CGFloat(step) / CGFloat(steps)
            try mouse(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part))
            try await pause(8)
        }
    }

    func drag(_ name: String, to: NSPoint, steps: Int = 10, hold: Int = 0) async throws {
        try await press(point(name), moveTo: to, steps: steps, hold: hold)
        try mouse(.leftMouseUp, to)
        try await settle()
    }
}

@MainActor
@Suite("Pestañas: cuando no entran todas", .serialized)
struct TabStripOverflowTests {
    static let names = (1...12).map { "Arreglar el checkout de la tienda número \($0)" }

    @Test("Si no entran, aparece la lista de todas y el borde avisa de qué lado hay más")
    func edges() async throws {
        let b = try await TabBarBench(TabsWorld([("main", Self.names)]), width: 900)
        #expect(b.strip.overflows && b.strip.hasMore == (left: false, right: true))
        #expect(!b.strip.hidden.contains(b.tabs.id(Self.names[0])) && b.strip.hidden.contains(b.tabs.id(Self.names[11])))
        _ = b.scroll(-10, at: NSPoint(x: 500, y: 20))
        #expect(await waitUntil { b.strip.hasMore == (left: true, right: true) && b.strip.hidden.contains(b.tabs.id(Self.names[0])) })
        for _ in 1...20 { _ = b.scroll(-50, at: NSPoint(x: 500, y: 20)) }
        #expect(await waitUntil { b.strip.hasMore == (left: true, right: false) && !b.strip.hidden.contains(b.tabs.id(Self.names[11])) })

        // Con lugar para todas no hay nada de eso: los títulos usan todo el ancho.
        for name in Self.names.dropFirst(2) { b.tabs.store.archive(b.tabs.id(name)) }
        #expect(await waitUntil { !b.strip.overflows && b.strip.hasMore == (left: false, right: false) && b.strip.hidden.isEmpty })
    }

    @Test("Al cambiar el ancho de la ventana, el botón aparece o se va una sola vez")
    func steady() async throws {
        let b = try await TabBarBench(TabsWorld([("main", Array(Self.names.prefix(4)))]), width: 1300)
        var changes: [Bool] = [b.strip.overflows]
        for width in stride(from: CGFloat(1300), through: 900, by: -15) {
            b.window.setContentSize(NSSize(width: width, height: 40))
            for _ in 1...4 {
                try await b.pause(15)
                if b.strip.overflows != changes.last { changes.append(b.strip.overflows) }
            }
        }
        #expect(changes == [false, true])
    }

    @Test("La pestaña que elegís con el teclado queda entera a la vista, sin quedar bajo el difuminado")
    func reveals() async throws {
        let b = try await TabBarBench(TabsWorld([("main", Self.names)]), width: 900)
        for index in [6, 11, 3, 0] {
            let id = b.tabs.id(Self.names[index])
            b.tabs.store.select(.session(id))
            #expect(await waitUntil {
                let frame = b.strip.frames[id]!
                return frame.minX >= b.visible.lowerBound + (index == 0 ? 0 : TabStrip.fade)
                    && frame.maxX <= b.visible.upperBound - (index == 11 ? 0 : TabStrip.fade)
            }, "\(index + 1): \(b.strip.frames[id]!) en \(b.visible)")
        }
    }

    @Test("Si deslizás con el trackpad apenas elegís una pestaña, la tira va con tus dedos; la inercia de antes no la frena")
    func trackpadWins() async throws {
        let b = try await TabBarBench(TabsWorld([("main", Self.names)]), width: 900)
        /// Lo que hace el trackpad: avisa, y AppKit mueve la tira.
        func slide(_ distance: CGFloat, phase: NSEvent.Phase = [], momentum: NSEvent.Phase = []) async throws {
            _ = b.scroll(0, dx: -distance, at: NSPoint(x: 500, y: 20), precise: true, phase: phase, momentum: momentum)
            b.strip.scroll(by: distance)
            try await b.pause(16)
        }
        b.tabs.store.select(.session(b.tabs.id(Self.names[0])))
        try await b.pause(30)
        for step in 1...15 {
            try await slide(20, phase: step == 1 ? .began : .changed)
            #expect(b.offset == CGFloat(step) * 20)
        }

        // La tira todavía viene con envión cuando elegís la última con el teclado: igual queda a la vista.
        let last = b.tabs.id(Self.names[11])
        b.tabs.store.select(.session(last))
        try await b.pause(30)
        for _ in 1...4 { try await slide(-3, momentum: .changed) }
        #expect(await waitUntil { b.strip.frames[last]!.maxX <= b.visible.upperBound })
    }

    @Test("Al mover con el teclado la pestaña abierta, la tira va con ella")
    func followsMoves() async throws {
        let b = try await TabBarBench(TabsWorld([("main", Self.names)]), width: 900)
        let id = b.tabs.id(Self.names[0])
        b.tabs.store.select(.session(id))
        try await b.settle()
        for _ in 1...6 {
            HiveNavigator.moveTab(b.tabs.store, by: 1)
            try await b.settle()
            #expect(await waitUntil {
                let frame = b.strip.frames[id]!
                return frame.minX >= b.visible.lowerBound && frame.maxX <= b.visible.upperBound - TabStrip.fade
            })
        }
        #expect(b.tabs.store.tabPosition(of: id)!.index == 6)

        // Si se mueve otra mientras mirás otra parte, la tira se queda donde está.
        for _ in 1...20 { _ = b.scroll(-50, at: NSPoint(x: 500, y: 20)) }
        let offset = b.offset
        b.tabs.store.moveTab(b.tabs.id(Self.names[1]), to: 11)
        try await b.settle()
        #expect(b.tabs.store.tabPosition(of: id)!.index == 5 && b.offset == offset)
    }

    @Test("Al abrir un proyecto con la última elegida, se ve")
    func revealsAtOpening() async throws {
        let world = try TabsWorld([("main", Self.names)])
        let id = world.id(Self.names[11])
        world.store.select(.session(id))
        let b = try await TabBarBench(world, width: 900)
        #expect(await waitUntil { !b.strip.hidden.contains(id) && b.strip.frames[id]!.maxX <= b.visible.upperBound })
    }

    @Test("El botón avisa si te espera una que no se ve; en la lista está el estado de cada una")
    func waiting() async throws {
        let b = try await TabBarBench(TabsWorld([("main", Array(Self.names.prefix(5))), ("checkout", Array(Self.names.suffix(5)))]), width: 900)
        let store = b.tabs.store, last = b.tabs.id(Self.names[11])
        store.activate(last)
        try await b.settle()
        try await b.picture("pestanas-muchas")
        store.handle([HiveEvent(sessionId: last, source: "claude", name: "Notification",
                                payload: ["notification_type": "permission_prompt", "message": "Permiso para correr migraciones"])])
        #expect(b.strip.hidden.contains(last))
        #expect(store.activity(of: b.tabs.project.activeSessions.filter { b.strip.hidden.contains($0.id) }).attention == 1)
        try await b.picture("pestanas-muchas-aviso")
        let session = try #require(store.sessionContext(last)?.session)
        #expect(AllTabsMenu.title(session, store.runtimes[last]) == "\(session.name) · Necesita permiso")
        store.select(.session(last))
        #expect(await waitUntil { !b.strip.hidden.contains(last) })
        try await b.picture("pestanas-muchas-final")
    }
}

@MainActor
@Suite("Pestañas: arrastrar con el mouse", .serialized)
struct TabStripDragTests {
    @Test("Una pestaña de otra rama va primera, apenas apretás o después de una pausa", arguments: [0, 400])
    func toFront(hold: Int) async throws {
        let b = try await TabBarBench(TabsWorld())
        try await b.drag("X", to: b.point("A", along: 0.05), hold: hold)
        #expect(b.tabs.tabs == "X A B C Y")
        #expect(b.strip.drag == nil && b.tabs.store.selection == .project(b.tabs.projectId))
        // Y se puede seguir ordenando.
        try await b.drag("A", to: b.point("Y", along: 0.9))
        #expect(b.tabs.tabs == "X B C Y A")
    }

    @Test("Mientras arrastrás, las demás hacen lugar y no se guarda nada hasta soltar")
    func preview() async throws {
        let b = try await TabBarBench(TabsWorld())
        let before = b.strip.frames
        try await b.press(b.point("A"), moveTo: b.point("B", along: 0.9))
        let drag = try #require(b.strip.drag)
        #expect(drag.id == b.tabs.id("A") && drag.target == 1)
        #expect(await waitUntil { b.strip.frames[b.tabs.id("B")]?.minX == before[b.tabs.id("A")]?.minX })
        #expect(b.strip.frames[b.tabs.id("C")] == before[b.tabs.id("C")])
        #expect(b.tabs.tabs == "A B C X Y")
        try b.mouse(.leftMouseUp, b.point("B"))
        try await b.settle()
        #expect(b.tabs.tabs == "B A C X Y")
    }

    @Test("La rama va una vez por tramo, también mientras arrastrás; con una sola rama no se muestra")
    func branchLabels() async throws {
        let b = try await TabBarBench(TabsWorld())
        let main = b.tabs.branch("main").id, checkout = b.tabs.branch("checkout").id
        #expect(Set(b.strip.labels.keys) == [main, checkout])
        let label = try #require(b.strip.labels[main])
        // La primera de cada tramo va después de su etiqueta; las otras, pegadas a la anterior.
        #expect(b.strip.frames[b.tabs.id("A")]?.minX == label + TabStrip.spacing)
        func gap(_ a: String, _ c: String) -> CGFloat { b.strip.frames[b.tabs.id(c)]!.minX - b.strip.frames[b.tabs.id(a)]!.maxX }
        #expect(gap("A", "B") == TabStrip.spacing && gap("C", "X") > 40)
        try await b.picture("pestanas-ramas")

        // X entre A y B: main queda en dos tramos.
        try await b.press(b.point("X"), moveTo: b.point("B", along: 0.9))
        #expect(await waitUntil { gap("A", "B") > 200 })
        try await b.picture("pestanas-arrastre")
        try b.mouse(.leftMouseUp, b.point("B"))
        try await b.settle()
        #expect(b.tabs.tabs == "A X B C Y")

        for name in ["X", "Y"] { b.tabs.store.archive(b.tabs.id(name)) }
        try await b.settle()
        #expect(b.strip.labels.isEmpty && b.strip.frames[b.tabs.id("A")]?.minX == 0)
    }

    @Test("Soltar fuera de la tira no pierde ni archiva nada: queda en el hueco que se veía")
    func dropOutside() async throws {
        let b = try await TabBarBench(TabsWorld())
        let end = try b.point("Y", along: 0.9)
        try await b.drag("B", to: NSPoint(x: end.x + 60, y: -300))
        #expect(b.tabs.tabs == "A C X Y B")
        try await b.drag("C", to: NSPoint(x: -50, y: 900), steps: 1) // de un solo salto
        #expect(b.tabs.tabs == "C A X Y B")
        #expect(b.tabs.project.activeSessions.count == 5 && b.tabs.store.alert == nil && b.tabs.store.undoAction == nil)
    }

    /// Cinco títulos largos en dos ramas, en una ventana donde entran justo.
    static let long = (1...5).map { "Arreglar el checkout de la tienda y los cupones \($0)" }

    @Test("El botón «Todas» no aparece ni se va en medio de un arrastre: se decide al soltar", arguments: [true, false])
    func steadyOverflow(cancels: Bool) async throws {
        let world = try TabsWorld([("main", Array(Self.long.prefix(3))), ("feature/checkout-cupones", Array(Self.long.suffix(2)))])
        let b = try await TabBarBench(world, width: 1850)
        #expect(!b.strip.overflows)
        let seen = b.visible.upperBound - b.visible.lowerBound
        var changes: [Bool] = []
        func watch(_ steps: Int = 25) async throws {
            for _ in 1...steps {
                if b.strip.overflows != changes.last { changes.append(b.strip.overflows) }
                try await b.pause(10)
            }
        }
        let front = try b.point(Self.long[0], along: 0.05)
        try await b.press(b.point(Self.long[4]), moveTo: front)
        try await watch()
        #expect(b.strip.drag?.target == 0 && b.visible.upperBound - b.visible.lowerBound == seen)
        if cancels { try b.escape() }
        try b.mouse(.leftMouseUp, front)
        try await watch(60)
        #expect(changes == [false])
    }

    @Test("Si al soltar queda una etiqueta de rama más y ya no entran, ahí aparece el botón")
    func overflowsAfterDrop() async throws {
        // Títulos cortos: no se achican, así la tira mide lo mismo antes y después de soltar.
        let b = try await TabBarBench(TabsWorld([("main", ["Uno", "Dos", "Tres"]), ("checkout", ["Cuatro", "Cinco"])]), width: 1300)
        let needed = b.strip.anchor!.frame.width
        let room = b.visible.upperBound - b.visible.lowerBound
        b.window.setContentSize(NSSize(width: 1300 - (room - needed) + 20, height: 40))
        try await b.settle()
        #expect(!b.strip.overflows)
        let front = try b.point("Uno", along: 0.05)
        try await b.press(b.point("Cinco"), moveTo: front)
        try await b.settle()
        #expect(b.strip.anchor!.frame.width > needed + 20 && !b.strip.overflows)
        try b.mouse(.leftMouseUp, front)
        #expect(await waitUntil { b.strip.overflows })
        #expect(b.tabs.tabs == "Cinco Uno Dos Tres Cuatro")
    }

    @Test("Escape cancela: queda como estaba aunque sigas moviendo, y la próxima vez vuelve a andar")
    func escape() async throws {
        let b = try await TabBarBench(TabsWorld())
        let front = try b.point("A", along: 0.05)
        try await b.press(b.point("Y"), moveTo: front)
        #expect(b.strip.drag?.target == 0)
        NSApp.sendEvent(try b.escapeKey())
        #expect(b.strip.drag == nil)
        try b.mouse(.leftMouseDragged, NSPoint(x: front.x + 20, y: 20))
        #expect(b.strip.drag == nil)
        try b.mouse(.leftMouseUp, front)
        try await b.settle()
        #expect(b.tabs.tabs == "A B C X Y")
        try await b.drag("Y", to: b.point("A", along: 0.05))
        #expect(b.tabs.tabs == "Y A B C X")
        // Cancelar sin haberla sacado de su lugar tampoco la elige.
        let c = try b.point("C")
        try await b.press(c, moveTo: NSPoint(x: c.x + 10, y: 20), steps: 3)
        try b.escape()
        try b.mouse(.leftMouseUp, c)
        try await b.settle()
        #expect(b.tabs.store.selection == .project(b.tabs.projectId))
    }

    @Test("Después de cancelar, otro Escape no llega a la terminal hasta que soltás el botón")
    func escapeAgain() async throws {
        let b = try await TabBarBench(TabsWorld())
        #expect(try !b.escape())
        let front = try b.point("A", along: 0.05)
        try await b.press(b.point("Y"), moveTo: front)
        for _ in 1...3 {
            #expect(try b.escape())
            try b.mouse(.leftMouseDragged, front)
        }
        #expect(b.strip.drag == nil)
        try b.mouse(.leftMouseUp, front)
        try await b.settle()
        #expect(try !b.escape() && b.tabs.tabs == "A B C X Y")
        // Si la pestaña se va mientras la arrastrás, tampoco queda tomado.
        try await b.press(b.point("Y"), moveTo: front)
        b.tabs.store.archive(b.tabs.id("Y"))
        try await b.pause()
        try b.mouse(.leftMouseUp, front)
        try await b.settle()
        #expect(try !b.escape() && b.strip.drag == nil)
    }

    @Test("Si mientras arrastrás se abre o se cierra otra, cae donde se ve; si se va la que arrastrás, no pasa nada")
    func changesMeanwhile() async throws {
        let b = try await TabBarBench(TabsWorld())
        try await b.press(b.point("Y"), moveTo: b.point("B", along: 0.8))
        #expect(b.strip.drag?.target == 1)
        b.tabs.store.archive(b.tabs.id("A"))
        try await b.pause()
        #expect(b.strip.drag?.target == 1) // sigue debajo del puntero, ahora después de B
        try b.mouse(.leftMouseUp, b.point("B"))
        try await b.settle()
        #expect(b.tabs.tabs == "B Y C X")

        try await b.press(b.point("X"), moveTo: b.point("B", along: 0.05))
        b.tabs.store.archive(b.tabs.id("X"))
        try await b.pause()
        #expect(b.strip.drag == nil)
        try b.mouse(.leftMouseUp, b.point("B"))
        try await b.settle()
        #expect(b.tabs.tabs == "B Y C")
    }

    @Test("El clic elige, con el pulso tembloroso también, y el doble clic renombra")
    func clicks() async throws {
        let b = try await TabBarBench(TabsWorld())
        try await b.click(b.point("B"))
        #expect(b.tabs.store.selection == .session(b.tabs.id("B")))
        let point = try b.point("X")
        try await b.drag("X", to: NSPoint(x: point.x + 3, y: point.y), steps: 2)
        #expect(b.tabs.store.selection == .session(b.tabs.id("X")) && b.tabs.tabs == "A B C X Y")
        try await b.click(b.point("C"), clicks: 2)
        #expect(b.tabs.store.rename != nil && b.tabs.tabs == "A B C X Y")
    }

    @Test("El clic elige aunque el mouse se mueva, mientras la pestaña quede en su lugar", arguments: [6, 8, 12, 20])
    func movingClick(distance: CGFloat) async throws {
        let b = try await TabBarBench(TabsWorld())
        func at(_ point: NSPoint, _ dx: CGFloat, _ dy: CGFloat = 0) -> NSPoint { NSPoint(x: point.x + dx, y: point.y + dy) }
        try await b.drag("X", to: at(b.point("X"), distance), steps: 4)
        #expect(b.tabs.store.selection == .session(b.tabs.id("X")))
        try await b.drag("B", to: at(b.point("B"), -distance), steps: 4)
        #expect(b.tabs.store.selection == .session(b.tabs.id("B")))
        // La última, hacia el final de la tira: no hay adónde ir.
        try await b.drag("Y", to: at(b.point("Y"), distance), steps: 4)
        #expect(b.tabs.store.selection == .session(b.tabs.id("Y")))
        // Soltar afuera, igual que en cualquier botón, no elige.
        try await b.drag("A", to: at(b.point("A"), distance, -60), steps: 4)
        #expect(b.tabs.store.selection == .session(b.tabs.id("Y")) && b.tabs.tabs == "A B C X Y" && b.strip.drag == nil)
        // De un salto, sin movimientos en el medio.
        try b.mouse(.leftMouseDown, b.point("C"))
        try b.mouse(.leftMouseUp, at(b.point("C"), distance))
        #expect(b.tabs.store.selection == .session(b.tabs.id("C")))
    }

    @Test("La ✕ con el mouse en movimiento: archiva si soltás en ella, y no si te vas o si arrastraste la pestaña y volviste")
    func movingCloseButton() async throws {
        let b = try await TabBarBench(TabsWorld())
        let end = try b.point("B", along: 1).x
        func cross(_ dx: CGFloat = 0) -> NSPoint { NSPoint(x: end - 16 + dx, y: 20) }
        // De la ✕ a la pestaña, sin cambiarla de lugar: no pasa nada.
        try await b.hover(cross())
        try await b.press(cross(), moveTo: cross(-30))
        try b.mouse(.leftMouseUp, cross(-30))
        try await b.settle()
        #expect(b.tabs.tabs == "A B C X Y" && b.tabs.store.selection == .project(b.tabs.projectId))
        // Hasta otro lugar y de vuelta a la ✕: te arrepentiste.
        try await b.hover(cross())
        try await b.press(cross(), moveTo: b.point("A", along: 0.05))
        #expect(b.strip.drag?.target == 0)
        try b.mouse(.leftMouseDragged, cross())
        #expect(b.strip.drag?.target == 1)
        try b.mouse(.leftMouseUp, cross())
        try await b.settle()
        #expect(b.tabs.tabs == "A B C X Y" && b.tabs.store.selection == .project(b.tabs.projectId))
        // Siete puntos sin salir de ella: es un clic.
        try await b.hover(cross())
        try await b.press(cross(-4), moveTo: cross(3), steps: 4)
        try b.mouse(.leftMouseUp, cross(3))
        try await b.settle()
        #expect(b.tabs.tabs == "A C X Y" && b.tabs.store.undoAction?.message == "Archivaste «B»")
    }

    @Test("La ✕ archiva; arrastrar desde la ✕ mueve la pestaña")
    func closeButton() async throws {
        let b = try await TabBarBench(TabsWorld())
        func cross(_ name: String) throws -> NSPoint { NSPoint(x: try b.point(name, along: 1).x - 16, y: 20) }
        try await b.hover(cross("B"))
        try await b.press(cross("B"), moveTo: b.point("A", along: 0.05))
        try b.mouse(.leftMouseUp, b.point("A"))
        try await b.settle()
        #expect(b.tabs.tabs == "B A C X Y")
        try await b.hover(cross("C"))
        try await b.click(cross("C"))
        #expect(b.tabs.tabs == "B A X Y" && b.tabs.store.selection == .project(b.tabs.projectId))
        #expect(b.tabs.store.undoAction?.message == "Archivaste «C»")
    }

    @Test("Sin estado que mostrar, el título ocupa toda la pestaña; la ✕ aparece encima, difumina el final y archiva")
    func titleUsesFreeSpace() async throws {
        let names = ["Revisar los tests de pagos que fallan en CI", "Migrar los pagos"]
        let b = try await TabBarBench(TabsWorld([("main", names)]))
        let title = ceil((names[0] as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width)
        // El logo, su separación y 12 puntos de cada lado: nada vacío.
        let asleep = try #require(b.strip.frames[b.tabs.id(names[0])]).width
        #expect(abs(asleep - (12 + 14 + 6 + title + 12)) <= 2, "\(asleep) \(title)")

        // La que tiene estado le guarda su lugar al lado.
        b.tabs.store.activate(b.tabs.id(names[1]))
        b.tabs.store.runtimes[b.tabs.id(names[1])]?.status = .idle
        try await b.settle()
        let other = ceil((names[1] as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width)
        let idle = try #require(b.strip.frames[b.tabs.id(names[1])]).width
        #expect(abs(idle - (12 + 14 + 6 + other + 30)) <= 2, "\(idle) \(other)")

        // Con el puntero encima nada cambia de tamaño, el comienzo se ve igual y el final se difumina.
        let frames = b.strip.frames, before = try b.ink()
        let cross = NSPoint(x: try b.point(names[0], along: 1).x - 16, y: 20)
        try await b.hover(cross)
        try await b.settle()
        #expect(b.strip.frames == frames && b.strip.crosses[b.tabs.id(names[0])] != nil)
        let after = try b.ink(), start = try b.point(names[0], along: 0).x, end = try b.point(names[0], along: 1).x
        let kept = CGFloat(after(start + 32, start + 120)) / CGFloat(before(start + 32, start + 120))
        #expect(kept > 0.9 && kept < 1.1, "\(kept)")
        #expect(after(end - 32, end - 25) < before(end - 32, end - 25) / 2)
        try await b.picture("pestanas-cerrar")
        try await b.click(cross)
        #expect(b.tabs.tabs == names[1])
    }

    @Test("Con el título cortado, la pestaña igual ocupa todo el ancho que le toca")
    func truncatedTitlesFill() async throws {
        let names = (1...6).map { "Arreglar el checkout de la tienda de repuestos número \($0)" }
        let b = try await TabBarBench(TabsWorld([("main", names)]), width: 900)
        #expect(names.allSatisfy { b.strip.frames[b.tabs.id($0)]?.width == 220 }, "\(b.strip.frames.values.map(\.width))")
    }

    @Test("Clic con la rueda archiva la pestaña que tocás, sin abrirla; soltar en otra no hace nada")
    func middleClick() async throws {
        let b = try await TabBarBench(TabsWorld())
        try b.middleClick(b.point("B"))
        try await b.settle()
        #expect(b.tabs.tabs == "A C X Y" && b.tabs.store.selection == .project(b.tabs.projectId))
        #expect(b.tabs.store.undoAction?.message == "Archivaste «B»")
        try b.middleClick(b.point("A"), up: b.point("C"))
        try b.middleClick(b.point("A"), button: 3)
        b.middleClick(NSPoint(x: 1290, y: 20)) // donde no hay pestañas
        #expect(b.tabs.tabs == "A C X Y")
    }

    @Test("Con agentes trabajando se arrastra igual")
    func whileWorking() async throws {
        let b = try await TabBarBench(TabsWorld())
        let store = b.tabs.store
        let activity = Task { @MainActor in
            var n = 0
            while !Task.isCancelled {
                n += 1
                for session in b.tabs.project.allSessions {
                    store.handle([HiveEvent(sessionId: session.id, source: "claude", name: n % 4 == 0 ? "Stop" : "PreToolUse",
                                            payload: ["tool_name": "Bash", "last_assistant_message": .string("Listo \(n)")])])
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        try await b.drag("Y", to: b.point("A", along: 0.05), steps: 40)
        activity.cancel()
        _ = await activity.value
        #expect(b.tabs.tabs == "Y A B C X")
    }

    @Test("Con muchas pestañas, arrastrar contra el borde hace avanzar la tira hasta la última")
    func edgeScroll() async throws {
        let names = (1...12).map { "Arreglar el checkout de la tienda número \($0)" }
        let b = try await TabBarBench(TabsWorld([("main", names)]), width: 900)
        #expect(b.offset == 0)
        let edge = NSPoint(x: 850, y: 20)
        try await b.press(b.point(names[0]), moveTo: edge)
        // Sin mover más el puntero, la tira sigue.
        #expect(await waitUntil { b.strip.drag?.target == 11 })
        #expect(b.offset > 1000)
        try b.mouse(.leftMouseUp, edge)
        try await b.settle()
        #expect(ProjectTabs.make(b.tabs.project).tabs.last?.session.name == names[0])

        // Y de vuelta. Soltar o cancelar frena la tira.
        let left = NSPoint(x: 195, y: 20)
        try await b.press(b.point(names[0]), moveTo: left)
        #expect(await waitUntil { b.offset < 1000 })
        b.strip.cancelDrag()
        let stopped = b.offset
        try await b.pause(100)
        #expect(b.offset == stopped && stopped > 0)
        try b.mouse(.leftMouseUp, left)
        #expect(ProjectTabs.make(b.tabs.project).tabs.last?.session.name == names[0])
    }

    @Test("La rueda del mouse mueve la tira de costado; el trackpad sigue como siempre")
    func wheel() async throws {
        let b = try await TabBarBench(TabsWorld([("main", (1...12).map { "Arreglar el checkout de la tienda número \($0)" })]), width: 900)
        let over = NSPoint(x: 500, y: 20)
        #expect(b.scroll(-0.1, at: over) == 40) // un paso lento
        #expect(b.scroll(-3, at: over) == 120 && b.scroll(1, at: over) == -40)
        #expect(b.scroll(-7, at: over, precise: true) == 7) // una rueda suave
        // El trackpad tiene fases, Shift con la rueda llega de costado, y fuera de la tira no pasa nada.
        #expect(b.scroll(-7, at: over, precise: true, phase: .changed) == 0)
        #expect(b.scroll(-7, at: over, precise: true, momentum: .changed) == 0)
        #expect(b.scroll(0, dx: -3, at: over) == 0)
        #expect(b.scroll(-3, at: NSPoint(x: 100, y: 20)) == 0)
        // No se pasa de los bordes.
        for _ in 1...20 { _ = b.scroll(-50, at: over) }
        #expect(b.offset == b.scroll.map { $0.documentView!.frame.width - $0.contentView.bounds.width })
        #expect(b.scroll(-3, at: over) == 0)
    }

    @Test("La rueda también anda mientras arrastrás: la pestaña sigue debajo del puntero")
    func wheelWhileDragging() async throws {
        let names = (1...12).map { "Arreglar el checkout de la tienda número \($0)" }
        let b = try await TabBarBench(TabsWorld([("main", names)]), width: 900)
        let point = NSPoint(x: 500, y: 20)
        try await b.press(b.point(names[0]), moveTo: point)
        let before = try #require(b.strip.drag)
        #expect(b.scroll(-10, at: point) == 400)
        let after = try #require(b.strip.drag)
        #expect(after.x == before.x + 400 && after.target > before.target)
        try b.mouse(.leftMouseUp, point)
        try await b.settle()
        #expect(ProjectTabs.make(b.tabs.project).tabs[after.target].session.name == names[0])
    }
}
