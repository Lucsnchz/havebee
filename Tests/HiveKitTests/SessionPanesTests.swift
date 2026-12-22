import AppKit
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// La ventana entera con un mouse propio y la cuenta de los cambios de tamaño de cada terminal: con cada uno, su
/// agente vuelve a dibujar toda la pantalla.
@MainActor
private final class PanesBench: NSObject {
    let daily: DailyWorld
    let bench: WindowBench
    let a: UUID, b: UUID, c: UUID
    var store: AppStore { daily.store }
    var window: NSWindow { bench.window }
    private var sizes: [UUID: CGSize] = [:]
    private var changes: [UUID: Int] = [:]

    init(layout: HiveLayout = .compact, appearance: NSAppearance.Name = .darkAqua, prepare: (DailyWorld) -> Void = { _ in }) async throws {
        await SharedMouse.take()
        daily = try DailyWorld()
        a = daily.id(DailyWorld.working)
        b = daily.id(DailyWorld.idle)
        c = daily.id("Terminal 1")
        for id in [a, b, c, daily.id(DailyWorld.pending)] { daily.store.launch(id) }
        daily.set(DailyWorld.working, .working)
        daily.set(DailyWorld.pending, .waiting, unseen: true)
        prepare(daily)
        let bench = try await WindowBench(daily, layout: layout, appearance: appearance, active: true)
        bench.window.orderFrontRegardless()
        self.bench = bench
        super.init()
        for id in [a, b, c] {
            sizes[id] = terminal(id).frame.size
            terminal(id).postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(frameChanged), name: NSView.frameDidChangeNotification, object: terminal(id))
        }
    }

    deinit { MainActor.assumeIsolated { SharedMouse.release() } }

    func terminal(_ id: UUID) -> HiveTerminalView { store.runtimes[id]!.terminal! }

    @objc private func frameChanged(_ note: Notification) {
        guard let changed = note.object as? HiveTerminalView, let id = [a, b, c].first(where: { terminal($0) === changed }) else { return }
        // En cero todavía no tiene lugar: SwiftTerm no lo cuenta.
        guard changed.frame.size != .zero, sizes[id] != changed.frame.size else { return }
        sizes[id] = changed.frame.size
        changes[id, default: 0] += 1
    }

    /// Cuántas veces cambió de tamaño cada una con lo que hace `action`.
    func resizes(_ action: () async throws -> Void) async throws -> [Int] {
        changes = [:]
        try await action()
        try await bench.pause(350)
        return [a, b, c].map { changes[$0] ?? 0 }
    }

    /// La terminal que recibiría lo que escribas.
    var typing: UUID? { [a, b, c].first { HiveNavigator.terminal(containing: window.firstResponder) === terminal($0) } }

    /// Si el teclado queda en `id`. Lo toma un instante después, y con toda la suite corriendo a la vez puede tardar.
    func types(_ id: UUID?) async -> Bool { await waitUntil { typing == id } }

    /// Las que están en la ventana, de izquierda a derecha.
    var onScreen: [UUID] {
        [a, b, c].filter { terminal($0).window === window }.sorted { frame($0).minX < frame($1).minX }
    }

    func frame(_ id: UUID) -> NSRect { terminal(id).convert(terminal(id).bounds, to: nil) }

    /// Por la aplicación, como llegan los de verdad: así los ven los vigilantes de eventos.
    func click(_ point: NSPoint, right: Bool = false, _ modifiers: NSEvent.ModifierFlags = []) async throws {
        try send(right ? .rightMouseDown : .leftMouseDown, point, modifiers)
        try await bench.pause(30)
        try send(right ? .rightMouseUp : .leftMouseUp, point, modifiers)
        try await bench.pause(300)
    }

    func send(_ type: NSEvent.EventType, _ point: NSPoint, _ modifiers: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        daily.world.currentEvent = event
        NSApp.sendEvent(event)
    }

    /// Para la captura las terminales se esconden, y macOS le pasaría el teclado de una a la otra.
    @discardableResult
    func snapshot(_ name: String) throws -> NSBitmapImageRep {
        window.makeFirstResponder(nil)
        return try bench.snapshot(name)
    }

    /// Los avisos que flotan sobre la ventana.
    var notices: [NSRect] {
        views(FloatingZone.Zone.self).map { $0.convert($0.bounds, to: nil) }.filter { $0.width > 20 }
    }

    func field(_ placeholder: String) -> NSTextField? { views(NSTextField.self).first { $0.placeholderString == placeholder } }

    func views<V: NSView>(_ type: V.Type, in view: NSView? = nil) -> [V] {
        let view = view ?? bench.host
        return ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    var table: NSTableView? { views(NSTableView.self).first }

    /// Un punto de una fila del árbol, con el proyecto abierto: los dos fijados, el divisor, «tienda», «main» y sus sesiones.
    func row(_ index: Int, x: CGFloat = 0.5) throws -> NSPoint {
        let list = try #require(table), rect = list.convert(list.rect(ofRow: index), to: nil)
        return NSPoint(x: rect.minX + rect.width * x, y: rect.midY)
    }
}

@MainActor
@Suite("Dos paneles en la ventana", .serialized)
struct SessionPanesTests {
    @Test("Abrir, cambiar y cerrar el panel le cambia el tamaño a cada terminal una sola vez")
    func resizesOnce() async throws {
        let p = try await PanesBench()
        #expect(await p.types(p.a))
        #expect(p.onScreen == [p.a])
        #expect(try await p.resizes { p.store.viewBeside(p.b) } == [1, 1, 0])
        #expect(await p.types(p.a))
        #expect(p.onScreen == [p.a, p.b])
        // A la par y sin pisarse.
        #expect(abs(p.frame(p.a).width - p.frame(p.b).width) <= 1 && p.frame(p.a).maxX < p.frame(p.b).minX)
        // Pasar el teclado no cambia ningún tamaño.
        #expect(try await p.resizes { p.store.focusPane(.right) } == [0, 0, 0])
        #expect(await p.types(p.b))
        // Otra pestaña, con la animación del clic: ocupa el lugar de la que tenía el teclado.
        #expect(try await p.resizes { withAnimation(.snappy) { p.store.select(.session(p.c)) } } == [0, 0, 1])
        #expect(await p.types(p.c))
        #expect(p.onScreen == [p.a, p.c])
        #expect(try await p.resizes { p.store.toggleBeside() } == [0, 0, 1])
        #expect(await p.types(p.c))
        #expect(p.onScreen == [p.c])
        #expect(try await p.resizes { p.store.toggleBeside() } == [0, 0, 1])
        #expect(await p.types(p.c))
        #expect(p.onScreen == [p.a, p.c])
        #expect(try await p.resizes { p.store.closeSecondPane() } == [1, 0, 0])
        #expect(await p.types(p.a))
        #expect(p.onScreen == [p.a])
        #expect(p.terminal(p.b).superview == nil && p.terminal(p.c).superview == nil)
    }

    @Test("La que sigue a la vista queda en la misma vista al abrir y cerrar el otro panel")
    func sameHost() async throws {
        let p = try await PanesBench()
        let host = try #require(p.terminal(p.a).superview)
        for change in [{ p.store.viewBeside(p.b) }, { p.store.viewBeside(p.c) }, { p.store.focusPane(.right) }, { p.store.focusPane(.left) },
                       { p.store.toggleBeside() }] {
            change()
            try await p.bench.pause(250)
            #expect(p.terminal(p.a).superview === host)
        }
    }

    @Test("Al pasar de la compacta al árbol y volver, cada terminal sigue en su panel y con su teclado, y cambia de tamaño una sola vez",
          arguments: [false, true], [false, true])
    func switchingLayout(both: Bool, second: Bool) async throws {
        let p = try await PanesBench(), typing = second ? p.b : p.a
        if both { p.store.viewBeside(p.b) }
        p.store.select(.session(typing))
        try await p.bench.pause(300)
        let shown = both ? [p.a, p.b] : [typing]
        for layout in [HiveLayout.tree, .compact, .tree, .compact] {
            let resizes = try await p.resizes {
                p.bench.defaults.set(layout.rawValue, forKey: "layout")
                try await p.bench.pause(400)
            }
            #expect(p.onScreen == shown && resizes == [p.a, p.b, p.c].map { shown.contains($0) ? 1 : 0 }, "\(layout): \(resizes)")
            #expect(await p.types(typing), "\(layout)")
        }
    }

    @Test("Con «Historial» o «Cambios» se achican los dos; si no entran queda el del teclado, y el otro vuelve solo")
    func sidePanels() async throws {
        let p = try await PanesBench()
        p.store.viewBeside(p.b)
        try await p.bench.pause(300)
        for panel in ["history", "changes"] {
            #expect(try await p.resizes { p.bench.defaults.set(panel, forKey: "sessionSidePanel") } == [1, 1, 0], "\(panel)")
            #expect(p.onScreen == [p.a, p.b] && p.frame(p.b).maxX < p.window.frame.width - 240)
            #expect([p.a, p.b].allSatisfy { p.frame($0).width >= PaneSplit.minPane - 20 })
            p.bench.defaults.set("", forKey: "sessionSidePanel")
            try await p.bench.pause(300)
        }
        // En una ventana de 1200 entran solos, pero no con el historial.
        p.window.setContentSize(CGSize(width: 1200, height: 800))
        try await p.bench.pause(400)
        #expect(p.onScreen == [p.a, p.b] && p.store.pairFits)
        #expect(try await p.resizes { p.bench.defaults.set("history", forKey: "sessionSidePanel") }[0] == 1)
        #expect(p.onScreen == [p.a] && !p.store.pairFits && p.store.shownSessions == [p.a])
        #expect(p.store.openPair == SessionPair(left: p.a, right: p.b))
        try p.snapshot("dos-paneles-05-no-entra")
        // También dice en qué está, igual que su pestaña.
        let name = DailyWorld.idle
        func strip() async throws -> String? { try await HomeBench.voiceOver(in: p.bench.host).map(\.label).first { $0.hasPrefix("Ver \(name), ") } }
        p.daily.set(name, .working)
        #expect(try await strip() == "Ver \(name), Trabajando…. No entra con «Historial» abierto")
        p.store.runtimes[p.b]?.backgroundAgents = 1
        #expect(try await strip() == "Ver \(name), En segundo plano…. No entra con «Historial» abierto")
        // La franja dice cuál falta, y un clic pasa a ella (el otro queda en la franja).
        try await p.click(NSPoint(x: 300, y: p.frame(p.a).maxY + 20))
        #expect(await p.types(p.b))
        #expect(p.onScreen == [p.b] && p.store.openPair == SessionPair(left: p.a, right: p.b))
        p.bench.defaults.set("", forKey: "sessionSidePanel")
        try await p.bench.pause(400)
        #expect(await p.types(p.b))
        #expect(p.onScreen == [p.a, p.b] && p.store.pairFits)
    }

    @Test("Un clic en un panel le pasa el teclado, también el botón derecho y el encabezado; soltarle algo, también")
    func clicks() async throws {
        let p = try await PanesBench()
        p.store.viewBeside(p.b)
        try await p.bench.pause(300)
        func center(_ id: UUID) -> NSPoint { NSPoint(x: p.frame(id).midX, y: p.frame(id).midY) }
        try await p.click(center(p.b))
        #expect(await p.types(p.b))
        #expect(p.store.selection == .session(p.b))
        try await p.click(center(p.a))
        #expect(await p.types(p.a))
        #expect(p.store.selection == .session(p.a))
        // El encabezado del segundo panel.
        try await p.click(NSPoint(x: p.frame(p.b).minX + 60, y: p.frame(p.b).maxY + 20))
        #expect(await p.types(p.b))
        #expect(p.store.selection == .session(p.b))
        // El menú del botón derecho actúa sobre esa terminal: la barra de arriba tiene que hablar de la misma.
        try p.send(.rightMouseDown, NSPoint(x: p.frame(p.a).minX - 4, y: p.frame(p.a).midY))
        try await p.bench.pause(300)
        #expect(await p.types(p.a))
        #expect(p.store.selection == .session(p.a))
        // Al soltarle un archivo, la terminal toma el teclado sola.
        p.window.makeFirstResponder(p.terminal(p.b))
        #expect(p.store.selection == .session(p.b))
        // La ✕ cierra el segundo y sigue el primero.
        try await p.click(NSPoint(x: p.frame(p.b).maxX - 8, y: p.frame(p.b).maxY + 20))
        #expect(await p.types(p.a))
        #expect(p.store.selection == .session(p.a) && p.store.openPair == nil)
        #expect(p.store.sessionContext(p.b)?.session.isArchived == false && p.store.runtimes[p.b]?.isRunning == true)
    }

    @Test("Un clic en un aviso que flota sobre un panel es para el aviso: el teclado no se mueve")
    func floatingNotices() async throws {
        let p = try await PanesBench(), mails = p.daily.id("Traducir los mails")
        p.store.viewBeside(p.b)
        try await p.bench.pause(300)
        /// Dónde está el aviso, sobre el panel derecho.
        func notice() async throws -> NSRect {
            #expect(await waitUntil { p.notices.count == 1 })
            try await p.bench.pause(300)
            let frame = try #require(p.notices.first)
            #expect(frame.maxX > p.frame(p.b).minX + 40)
            return frame
        }
        // «Deshacer», el texto y la ✕.
        for (fromRight, archived) in [(CGFloat(65), false), (190, true), (17, true)] {
            p.store.archive(mails)
            let frame = try await notice()
            try await p.click(NSPoint(x: frame.maxX - fromRight, y: frame.midY))
            #expect(p.store.selection == .session(p.a) && p.typing == p.a, "\(fromRight)")
            #expect(p.store.sessionContext(mails)?.session.isArchived == archived && (p.store.undoAction == nil) == (fromRight != 190))
            p.store.dismissUndo()
            p.store.restoreArchived(mails, select: false)
            #expect(await waitUntil { p.notices.isEmpty })
        }
        // El de git, arriba.
        p.store.gitProblems[p.daily.id("tienda")] = GitProblem(message: "fatal: detected dubious ownership in repository")
        let frame = try await notice()
        for fromRight in stride(from: CGFloat(10), to: 60, by: 7) where p.store.gitProblem != nil {
            try await p.click(NSPoint(x: frame.maxX - fromRight, y: frame.maxY - 19))
            #expect(p.store.selection == .session(p.a) && p.typing == p.a, "\(fromRight)")
        }
        #expect(p.store.gitProblem == nil)
        // Cuando se fue, ahí vuelve a estar el panel.
        #expect(await waitUntil { p.notices.isEmpty })
        try await p.click(NSPoint(x: frame.maxX - 17, y: frame.maxY - 60))
        #expect(await p.types(p.b))
    }

    @Test("Un clic en un panel también le saca el teclado a un campo de texto, menos a la búsqueda de esa terminal",
          arguments: [HiveLayout.compact, .tree])
    func clicksFromTextField(layout: HiveLayout) async throws {
        let p = try await PanesBench(layout: layout) { daily in
            let tienda = daily.store.project(daily.id("tienda"))!
            for id in [tienda.id] + tienda.branches.map(\.id) { daily.store.setExpanded(id, true) }
            for id in [daily.id(DailyWorld.working), daily.id(DailyWorld.idle)] {
                daily.store.history.append(HistoryEntry(date: daily.world.now, role: .user, text: "Validá el stock"), sessionId: id,
                                           agentName: "Claude Code")
            }
        }
        p.bench.defaults.set("history", forKey: "sessionSidePanel")
        p.store.viewBeside(p.b)
        try await p.bench.pause(500)
        /// Escribiendo en «Buscar en el historial».
        func search() async throws {
            let field = try #require(p.field("Buscar en el historial"))
            p.window.makeFirstResponder(field)
            try await p.bench.pause(100)
            #expect(p.typing == nil && p.window.firstResponder is NSTextView)
        }
        func header() -> NSPoint { NSPoint(x: p.frame(p.b).minX + 60, y: p.frame(p.b).maxY + 20) }
        // El encabezado del segundo panel, tenga o no el teclado.
        for _ in 1...2 {
            try await search()
            try await p.click(header())
            #expect(await p.types(p.b))
            #expect(p.store.selection == .session(p.b))
        }
        // El borde del otro.
        try await search()
        try await p.click(NSPoint(x: p.frame(p.a).minX - 4, y: p.frame(p.a).midY))
        #expect(await p.types(p.a))
        // Su pestaña, o su fila en el árbol.
        try await search()
        try await p.click(layout == .compact ? NSPoint(x: 700, y: p.window.contentLayoutRect.maxY - 20) : p.row(6))
        #expect(await p.types(p.b))
        #expect(p.store.selection == .session(p.b))
        // La barra de ⌘F del otro panel ya se lo queda ella.
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        p.terminal(p.b).performTextFinderAction(item)
        try await p.bench.pause(200)
        let find = try #require(p.views(NSSearchField.self).first)
        p.store.focusPane(.left)
        #expect(await p.types(p.a))
        try await search()
        try await p.click(find.convert(NSPoint(x: 60, y: find.bounds.midY), to: nil))
        try await p.bench.pause(300)
        #expect(p.typing == p.b && p.window.firstResponder !== p.terminal(p.b) && p.store.selection == .session(p.b))
    }

    @Test("⌥ clic en una pestaña la pone al lado; un doble clic no la abre y la cierra")
    func optionClickOnTab() async throws {
        let b = try await TabBarBench(TabsWorld()), tabs = b.tabs, store = tabs.store
        func click(_ name: String, _ modifiers: NSEvent.ModifierFlags = [], count: Int = 1) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.sendEvent(try #require(NSEvent.mouseEvent(
                    with: type, location: b.point(name), modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: b.window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)))
                try await b.pause(20)
            }
            try await b.settle()
        }
        try await click("A")
        #expect(store.selection == .session(tabs.id("A")))
        #expect(try b.help("X")?.last == "⌘4 · Doble clic para renombrar · ⌥ clic para verla al lado")
        try await click("X", .option)
        try await click("X", .option, count: 2)
        #expect(store.selection == .session(tabs.id("A")) && store.openPair == SessionPair(left: tabs.id("A"), right: tabs.id("X")))
        #expect(try b.help("A")?.contains("Panel izquierdo (⌥⌘←)") == true && b.help("X")?.contains("Panel derecho (⌥⌘→)") == true)
        // Con otra tecla es un clic común, y sobre la de al lado la cierra.
        try await click("X", [.option, .shift])
        #expect(store.selection == .session(tabs.id("X")))
        try await click("A", .option)
        #expect(store.selection == .session(tabs.id("X")) && store.openPair == nil)
    }

    @Test("En el árbol, ⌥ clic en una sesión la pone al lado y un clic común la abre, como siempre")
    func treeRows() async throws {
        let p = try await PanesBench(layout: .tree) { daily in
            let tienda = daily.store.project(daily.id("tienda"))!
            for id in [tienda.id] + tienda.branches.map(\.id) { daily.store.setExpanded(id, true) }
        }
        try await p.click(p.row(6), .option)
        #expect(p.store.openPair == SessionPair(left: p.a, right: p.b) && p.store.selection == .session(p.a) && p.table?.selectedRow == 5)
        #expect(p.onScreen == [p.a, p.b])
        try await p.click(p.row(6))
        #expect(p.store.selection == .session(p.b))
        // En la sangría también.
        try await p.click(p.row(7, x: 0.05), .option)
        #expect(p.store.selection == .session(p.b) && p.store.openPair == SessionPair(left: p.c, right: p.b))
        try await p.click(p.row(5))
        #expect(p.store.selection == .session(p.a) && p.store.openPair == SessionPair(left: p.c, right: p.a))
        try p.snapshot("dos-paneles-06-arbol")
        // En la app, el contenido sigue debajo de la barra: el encabezado del panel tiene que quedar más abajo que ella.
        p.window.styleMask.insert(.fullSizeContentView)
        try await p.bench.pause(400)
        #expect(p.frame(p.a).maxY + 30 <= p.window.contentLayoutRect.maxY && p.frame(p.c).maxY <= p.window.contentLayoutRect.maxY)
        try p.snapshot("dos-paneles-07-arbol-barra")
    }

    @Test("El divisor se arrastra, los paneles se acomodan una vez al soltar y el ancho se recuerda")
    func divider() async throws {
        let p = try await PanesBench()
        p.store.viewBeside(p.b)
        try await p.bench.pause(300)
        let start = NSPoint(x: (p.frame(p.a).maxX + p.frame(p.b).minX) / 2, y: 400), before = p.frame(p.a).width
        let dragging = try await p.resizes {
            try p.send(.leftMouseDown, start)
            for step in 1...10 { try p.send(.leftMouseDragged, NSPoint(x: start.x + CGFloat(step) * 30, y: 400)) }
        }
        #expect(dragging == [0, 0, 0])
        try p.snapshot("dos-paneles-04-divisor")
        #expect(try await p.resizes { try p.send(.leftMouseUp, NSPoint(x: start.x + 300, y: 400)) } == [1, 1, 0])
        #expect(abs(p.frame(p.a).width - before - 300) <= 1)
        // Hasta donde sigue entrando el otro.
        for (type, x) in [(NSEvent.EventType.leftMouseDown, start.x + 300), (.leftMouseUp, start.x + 5000)] {
            try p.send(type, NSPoint(x: x, y: 400))
        }
        try await p.bench.pause(300)
        #expect(p.frame(p.b).width > PaneSplit.minPane - 20 && p.frame(p.b).width < PaneSplit.minPane)
        let saved = p.bench.defaults.double(forKey: "sessionPaneFraction")
        #expect(saved > 0.7 && saved < 1)
        // Otro par se abre con el mismo ancho.
        let left = p.frame(p.a).width
        p.store.toggleBeside()
        p.store.viewBeside(p.c)
        try await p.bench.pause(300)
        #expect(p.onScreen == [p.a, p.c] && p.frame(p.a).width == left)
    }

    @Test("Si la elegida todavía no abrió su terminal, lo que escribís no le llega a la de al lado")
    func withoutTerminal() async throws {
        let p = try await PanesBench()
        let mails = p.daily.id("Traducir los mails")
        p.store.viewBeside(mails)
        try await p.bench.pause(300)
        #expect(await p.types(p.a))
        p.store.tearDown(p.store.runtimes[mails]?.terminal)
        p.store.runtimes[mails]?.terminal = nil
        p.store.focusPane(.right)
        try await p.bench.pause(300)
        #expect(await p.types(nil))
        #expect(p.store.selection == .session(mails))
        // Volvés a la otra antes de que abra: cuando su terminal aparece, no te saca el teclado.
        p.store.select(.session(p.a))
        #expect(await p.types(p.a))
        p.store.runtimes[mails]?.status = .dormant
        p.store.launch(mails)
        #expect(await waitUntil { p.store.runtimes[mails]?.terminal?.window != nil })
        try await p.bench.pause(300)
        #expect(p.store.selection == .session(p.a) && p.typing == p.a)
    }

    @Test("⏎ retoma la que se cerró solo si tiene el teclado")
    func returnKey() async throws {
        let p = try await PanesBench()
        p.store.viewBeside(p.b)
        p.store.setStatus(p.store.runtimes[p.b]!, .exited(0))
        try await p.bench.pause(300)
        func pressReturn() throws -> Bool {
            p.window.performKeyEquivalent(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: p.window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 0x24)))
        }
        #expect(try !pressReturn() && p.store.runtimes[p.b]?.status.isExited == true)
        p.store.focusPane(.right)
        try await p.bench.pause(300)
        #expect(try pressReturn())
        #expect(await waitUntil { p.store.runtimes[p.b]?.status.isExited == false })
    }

    @Test("Cómo se ve: cuál tiene el teclado se nota en el borde, el encabezado y la pestaña", arguments: [NSAppearance.Name.darkAqua, .aqua])
    func looks(appearance: NSAppearance.Name) async throws {
        let suffix = appearance == .darkAqua ? "" : "-claro"
        let p = try await PanesBench(appearance: appearance)
        p.store.viewBeside(p.b)
        try await p.bench.pause(300)
        /// El borde de cada panel, a media altura.
        func edges(_ rep: NSBitmapImageRep) -> [String] {
            [p.a, p.b].map { id in
                let color = WindowBench.color(rep, p.frame(id).minX - 7, 500)
                return [color.redComponent, color.greenComponent, color.blueComponent].map { String(Int(($0 * 255).rounded())) }.joined(separator: ",")
            }
        }
        let left = edges(try p.snapshot("dos-paneles-01-izquierdo\(suffix)"))
        p.store.focusPane(.right)
        try await p.bench.pause(300)
        let right = edges(try p.snapshot("dos-paneles-02-derecho\(suffix)"))
        #expect(left[0] == right[1] && left[1] == right[0] && left[0] != left[1], "\(left) \(right)")
        p.bench.defaults.set("history", forKey: "sessionSidePanel")
        try await p.bench.pause(400)
        try p.snapshot("dos-paneles-03-historial\(suffix)")
    }

    @Test("Los atajos: ⌘D, y ⌥⌘← y ⌥⌘→ para pasar de un panel al otro")
    func shortcuts() {
        typealias Shortcut = HiveCommands.Shortcut
        #expect([Shortcut.beside, .leftPane, .rightPane].map(\.description) == ["⌘D", "⌥⌘←", "⌥⌘→"])
        #expect(Shortcut.all.contains(.beside) && Shortcut.all.contains(.leftPane) && Shortcut.all.contains(.rightPane))
    }
}
