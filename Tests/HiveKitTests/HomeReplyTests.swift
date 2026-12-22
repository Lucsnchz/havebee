import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// El Inicio en una ventana, con un mouse y un teclado que solo existen para ella.
@MainActor
final class HomeBench {
    let world: HomeWorld
    let window: NSWindow
    let host: NSView
    private let defaults = SnapshotDefaults()
    var store: AppStore { world.store }

    init(_ world: HomeWorld, size: CGSize = CGSize(width: 1848, height: 1000), content: AnyView? = nil) async throws {
        await SharedMouse.take()
        _ = NSApplication.shared
        self.world = world
        host = NSHostingView(rootView: (content ?? AnyView(EmptyDetailView())).environment(world.store).environment(\.hiveNow, Snapshot.now)
            .environment(\.controlActiveState, .key)
            .frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor))
            .defaultAppStorage(defaults.defaults))
        window = ActiveWindow(contentRect: NSRect(origin: NSPoint(x: -9000, y: -9000), size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        // Al arrancar la suite el hilo principal está ocupado y puede tardar segundos: un clic antes de dibujarse se pierde.
        _ = await waitUntil { !host.needsDisplay }
        try await pause(250)
    }

    deinit {
        MainActor.assumeIsolated {
            window.close()
            SharedMouse.release()
        }
    }

    func pause(_ milliseconds: Int = 80) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    /// Un clic, medido desde arriba a la izquierda. `count`: 2 es el segundo de un doble clic.
    func click(_ x: CGFloat, _ y: CGFloat, count: Int = 1) async throws {
        let point = NSPoint(x: x, y: host.bounds.height - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: count, pressure: type == .leftMouseUp ? 0 : 1))
            world.world.currentEvent = event
            window.sendEvent(event)
            world.world.currentEvent = nil
        }
        try await pause()
    }

    /// Dónde está una tarjeta de la primera fila (cinco por fila en 1920) y su «Responder».
    static func card(_ column: Int) -> CGPoint { CGPoint(x: 32 + CGFloat(column) * 360 + 150, y: 165) }
    static func reply(_ column: Int) -> CGPoint { CGPoint(x: 32 + CGFloat(column) * 360 + 344 - 45, y: 201) }

    func key(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) async throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(try #require(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
        }
        try await pause()
    }

    func type(_ text: String) async throws {
        for character in text { try await key(String(character), code: character == " " ? 49 : 0) }
    }

    /// Si el teclado está en un campo de texto.
    var isWriting: Bool { window.firstResponder is NSTextView }

    /// Dónde está en la ventana el campo que tiene el teclado.
    var field: CGRect {
        guard let view = (window.firstResponder as? NSTextView)?.enclosingScrollView else { return .null }
        return view.convert(view.bounds, to: nil)
    }

    /// Toca «Responder» en la tarjeta de esa columna y espera a que el campo tenga el teclado.
    func openReply(_ column: Int) async throws {
        try await click(Self.reply(column).x, Self.reply(column).y)
        #expect(await waitUntil { isWriting })
        try await pause()
    }

    func enter(_ flags: NSEvent.ModifierFlags = []) async throws { try await key("\r", code: 36, flags: flags) }
    func escape() async throws { try await key("\u{1B}", code: 53) }

    /// Lo que VoiceOver encuentra en la ventana: el nombre de cada cosa y sus acciones. SwiftUI lo arma recién cuando
    /// algo lo pide, y acá se lo pide solo a este proceso.
    func voiceOver() async throws -> [(label: String, actions: [NSAccessibilityCustomAction])] { try await Self.voiceOver(in: host) }

    static func voiceOver(in host: NSView) async throws -> [(label: String, actions: [NSAccessibilityCustomAction])] {
        NSApplication.shared.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        defer { NSApplication.shared.setValue(false, forKey: "accessibilityEnhancedUserInterface") }
        try await Task.sleep(for: .milliseconds(80))
        func read(_ element: NSObject) -> [(String, [NSAccessibilityCustomAction])] {
            let label = element.value(forKey: "accessibilityLabel") as? String ?? ""
            let actions = element.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []
            return [(label, actions)] + (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).flatMap(read)
        }
        return read(host)
    }

    /// Con HIVE_SNAPSHOTS guarda cómo se ve ahora, en oscuro y en claro.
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
}

extension HomeWorld {
    /// Anota lo que le llega a la terminal de una sesión, por el mismo camino que el teclado.
    func record(_ name: String) -> () -> [UInt8] {
        var sent: [UInt8] = []
        let id = id(name)
        runtime(name).terminal?.onUserInput = { [store] data in
            sent += data
            store.userInput(id, data)
        }
        return { sent }
    }

    /// Lo que dejó el historial de una sesión.
    func log(_ name: String, _ entries: [(HistoryEntry.Role, String)]) {
        for (role, text) in entries {
            store.history.append(HistoryEntry(date: Snapshot.now, role: role, text: text), sessionId: id(name), agentName: "Claude Code")
        }
        store.historyVersions[id(name), default: 0] += 1
    }

    static let longReply = """
    ## Listo: agregué la validación de stock

    Ahora el pedido no se puede confirmar si **falta stock** de algún producto. Cambié tres cosas:

    - `Order.php` revisa las cantidades antes de guardar.
    - El carrito avisa cuál producto no alcanza.
    - Los tests cubren el caso de dos compras a la vez.

    ```php
    if ($item->quantity > $item->product->stock) {
        throw new OutOfStock($item->product);
    }
    ```

    Los 48 tests pasan. ¿Querés que también lo muestre en la ficha del producto, o lo dejamos para después?
    """
}

@MainActor
@Suite("Contestar desde el Inicio", .serialized)
struct HomeReplyTests {
    private let stock = "Agregá validación de stock"
    private let api = "Migrá la API de pagos a la v2"
    private let push = "Notificaciones push"

    @Test("Con el mouse y el teclado: «Responder» despliega sin abrir la sesión, Enter manda una sola vez y Espacio escribe")
    func typing() async throws {
        let w = try HomeWorld.busy()
        w.log(stock, [(.user, "agregá la validación"), (.assistant, HomeWorld.longReply)])
        let sent = w.record(stock)
        let bench = try await HomeBench(w)
        try await bench.openReply(2)
        #expect(w.store.homeReplies.openId == w.id(stock))
        #expect(w.store.selection == nil)
        #expect(!w.runtime(stock).unseen)
        try await bench.picture("inicio-responder-1920")
        try await bench.type("dale, segui")
        #expect(await waitUntil { w.store.homeReplies.text == "dale, segui" })
        #expect(w.store.selection == nil && sent().isEmpty)
        try await bench.enter(.shift)
        #expect(await waitUntil { w.store.homeReplies.text == "dale, segui\n" })
        #expect(sent().isEmpty)
        try await bench.type("ya")
        try await bench.enter()
        #expect(await waitUntil { sent().last == 13 })
        #expect(String(decoding: sent().dropLast(), as: UTF8.self) == "dale, segui ya")
        #expect(sent().filter { $0 == 13 }.count == 1)
        #expect(await waitUntil { w.runtime(stock).status == .working })
        // Se pliega, no queda borrador y seguís en el Inicio.
        #expect(w.store.homeReplies.openId == nil && !w.store.homeReplies.hasDraft(w.id(stock)))
        #expect(w.store.selection == nil && w.store.alert == nil)
    }

    @Test("Con VoiceOver, «Leer» está entre las acciones de la tarjeta aunque el botón aparezca solo con el puntero")
    func readWithVoiceOver() async throws {
        let w = try HomeWorld.busy()
        let old = "Geocodificar direcciones viejas de clientes"
        let bench = try await HomeBench(w)
        let found = try await bench.voiceOver()
        #expect(!found.contains { $0.label == "Leer: \(old)" })
        let card = try #require(found.first { $0.label.hasPrefix(old) })
        #expect(card.actions.map(\.name) == ["Leer"])
        // Donde el botón está siempre, no se repite; sin respuesta no hay qué leer.
        #expect(found.contains { $0.label == "Responder: \(stock)" })
        #expect(found.first { $0.label.hasPrefix(stock) }?.actions.isEmpty == true)
        #expect(found.first { $0.label.hasPrefix("Claude 1") }?.actions.isEmpty == true)
        #expect(card.actions.first?.handler?() == true)
        #expect(await waitUntil { w.store.homeReplies.openId == w.id(old) })
        #expect(w.store.selection == nil)
    }

    @Test("Tocar la tarjeta abre la sesión; desplegada, solo el encabezado. Esc la pliega y guarda lo escrito")
    func opening() async throws {
        let w = try HomeWorld.busy()
        let bench = try await HomeBench(w)
        try await bench.openReply(2)
        try await bench.type("dale")
        // La respuesta y el campo no la abren.
        try await bench.click(HomeBench.card(2).x, HomeBench.card(2).y + 50)
        #expect(w.store.selection == nil)
        try await bench.click(HomeBench.card(2).x, HomeBench.card(2).y + 90)
        try await bench.escape()
        #expect(await waitUntil { w.store.homeReplies.openId == nil })
        #expect(w.store.homeReplies.hasDraft(w.id(stock)))
        // «Seguir escribiendo» lo trae de vuelta, y el encabezado abre la sesión.
        try await bench.openReply(2)
        #expect(await waitUntil { w.store.homeReplies.text == "dale" })
        try await bench.click(HomeBench.card(2).x, HomeBench.card(2).y)
        #expect(await waitUntil { w.store.selection == .session(w.id(stock)) })
        #expect(w.store.homeReplies.hasDraft(w.id(stock)))
        w.store.select(nil)
        try await bench.pause(250)
        try await bench.click(HomeBench.card(1).x, HomeBench.card(1).y)
        #expect(await waitUntil { w.store.selection == .session(w.id("Reporte de ventas")) })
    }

    @Test("Doble clic en «Responder»: el segundo cae en el encabezado, y no abre la sesión")
    func doubleClick() async throws {
        let w = try HomeWorld.busy()
        let bench = try await HomeBench(w)
        let failed = w.id("Reporte de ventas"), point = HomeBench.reply(1)
        try await bench.click(point.x, point.y)
        #expect(await waitUntil { w.store.homeReplies.openId == failed })
        try await bench.pause(100)
        try await bench.click(point.x, point.y, count: 2)
        try await bench.pause(200)
        #expect(w.store.selection == nil && w.store.homeReplies.openId == failed)
        // Uno suelto, sí.
        try await bench.click(point.x, point.y)
        #expect(await waitUntil { w.store.selection == .session(failed) })
    }

    @Test("Doble clic en «Seguir escribiendo»: el segundo no manda la respuesta, aunque «Mandar» quede ahí")
    func doubleClickOnSend() async throws {
        let w = try HomeWorld.busy()
        let sent = w.record(stock)
        let bench = try await HomeBench(w)
        try await bench.openReply(2)
        try await bench.type("dale")
        let send = CGPoint(x: HomeBench.reply(3).x + 10, y: bench.host.bounds.height - bench.field.minY + 28)
        try await bench.click(send.x, send.y, count: 2)
        try await bench.pause(200)
        #expect(sent().isEmpty && w.store.homeReplies.text == "dale")
        try await bench.click(send.x, send.y)
        #expect(await waitUntil { sent().last == 13 })
    }

    @Test("En una ventana baja, el Inicio baja hasta que se ve el campo")
    func scrollsIntoView() async throws {
        let w = try HomeWorld.busy()
        w.log(stock, [(.assistant, HomeWorld.longReply)])
        let bench = try await HomeBench(w, size: CGSize(width: 1028, height: 420))
        w.store.openHomeReply(w.id(stock))
        #expect(await waitUntil { bench.isWriting && w.store.homeReplies.answerHeight > 200 })
        try await bench.type("dale")
        let field = try #require(bench.window.firstResponder as? NSView)
        #expect(await waitUntil { bench.host.bounds.contains(field.convert(field.bounds, to: nil)) })
        #expect(await waitUntil { w.store.homeReplies.text == "dale" })
        // Crece con lo que escribís, hasta ocho renglones.
        let one = field.frame.height
        try await bench.enter(.shift)
        try await bench.type("y")
        #expect(await waitUntil { abs((field.enclosingScrollView?.frame.height ?? 0) - one * 2) < 3 })
        try await bench.picture("inicio-responder-bajo")
        // Lo que tecleás, «Mandar» y el motivo por el que no se puede mandar siguen a la vista.
        for _ in 0..<5 { try await bench.enter(.shift) }
        try await bench.type("fin")
        try await bench.pause(200)
        #expect(abs(bench.field.height - one * 7) < 6)
        #expect(bench.field.minY > 40, "\(bench.field)")
        let scroll = try #require(field.enclosingScrollView?.superview?.enclosingScrollView)
        w.set(stock, .attention, unseen: true, notice: "Pide permiso para Bash: rm -rf storage/logs")
        try await bench.pause(200)
        #expect(bench.field.minY > 60, "\(bench.field)")
        try await bench.picture("inicio-responder-bajo-motivo")
        // Si te fuiste a mirar otra parte, no te trae de vuelta porque algo cambió; recién cuando escribís.
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try await bench.pause(200)
        #expect(bench.field.maxY < 0, "\(bench.field)")
        w.set(stock, .waiting)
        try await bench.pause(200)
        w.set(stock, .attention, unseen: true, notice: "Pide permiso para Bash: rm -rf storage/logs")
        try await bench.pause(200)
        #expect(scroll.contentView.bounds.minY == 0)
        try await bench.type("!")
        try await bench.pause(200)
        #expect(bench.field.minY > 40, "\(bench.field)")
        w.store.homeReplies.text = String(repeating: "otro renglón\n", count: 20)
        #expect(await waitUntil { abs((field.enclosingScrollView?.frame.height ?? 0) - one * ReplyField.maxLines) < 5 })
    }

    @Test("Mientras escribís, otra sesión cambia de grupo: el campo sigue con el teclado y la tarjeta en su lugar")
    func keepsFocus() async throws {
        let w = try HomeWorld.busy()
        let bench = try await HomeBench(w)
        try await bench.openReply(3)
        try await bench.type("uno")
        let field = bench.field
        w.set("Migrá la API de pagos a la v2", .waiting, unseen: true)
        w.set(stock, .working)
        w.set("Notificaciones push", .working)
        try await bench.pause()
        #expect(bench.field == field)
        try await bench.type(" dos")
        #expect(await waitUntil { w.store.homeReplies.text == "uno dos" })
        // La propia pasa a trabajar: se queda en su grupo y tampoco pierde el teclado.
        w.set("Revisá los tests de pagos", .working)
        try await bench.pause()
        try await bench.type(" tres")
        #expect(await waitUntil { w.store.homeReplies.text == "uno dos tres" })
        #expect(bench.field == field)
    }

    /// Un aviso de Claude, por el mismo camino que los de verdad.
    private func hook(_ w: HomeWorld, _ name: String, _ event: String, _ payload: JSONValue = [:]) {
        w.store.handle([HiveEvent(sessionId: w.id(name), source: "claude", name: event, payload: payload)])
    }

    @Test("El campo no se corre ni un punto cuando las demás terminan, piden permiso o lo resuelven", arguments: [1848, 1028] as [CGFloat])
    func staysInPlace(width: CGFloat) async throws {
        let w = try HomeWorld.busy()
        let sent = w.record(stock)
        let bench = try await HomeBench(w, size: CGSize(width: width, height: 1000))
        w.store.openHomeReply(w.id(stock))
        #expect(await waitUntil { bench.isWriting })
        try await bench.type("dale")
        try await bench.pause(200)
        let field = bench.field
        #expect(!field.isEmpty)
        // La más usada pasa a ser la que recién terminó.
        w.world.advance(60)
        hook(w, api, "Stop", ["last_assistant_message": "Listo."])
        try await bench.pause()
        #expect(w.runtime(api).status == .waiting && bench.field == field)
        // El permiso de arriba, que ocupa tres renglones, se resuelve y termina.
        hook(w, push, "PostToolUse", ["tool_name": "Bash"])
        hook(w, push, "Stop", ["last_assistant_message": "Listo."])
        try await bench.pause()
        #expect(w.runtime(push).status == .waiting && bench.field == field)
        // Otra pide uno: se ve en su tarjeta, con el color y lo que pide.
        hook(w, api, "PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "php artisan migrate --force && php artisan db:seed --class=PermisosSeeder"]])
        try await bench.pause()
        #expect(w.runtime(api).status == .attention && bench.field == field)
        try await bench.picture("inicio-quieto-\(Int(width) + 72)")
        // El resumen de arriba no espera.
        #expect(w.store.homePlaces.count(.attention, .failed, .waiting) == 6 && w.store.homePlaces.count(.working) == 1)
        // «Mandar» sigue debajo del mouse, y al plegarla cada una va a su grupo.
        try await bench.enter()
        #expect(await waitUntil { sent().last == 13 })
        #expect(w.store.homeReplies.places == nil)
        #expect(w.groups.map(\.title) == ["Necesitan permiso", "Se cortaron", "Tu turno", "Trabajando", "En pausa", "Recientes"])
        #expect(w.groups[0].items.map(\.session.name) == [api])
    }

    @Test("Una de arriba que pasa a pedir permiso no crece mientras escribís: lo que pide entra en el alto que tenía")
    func heldHeight() async throws {
        let w = try HomeWorld([HomeWorld.Entry(project: "api", session: api, pending: true),
                               HomeWorld.Entry(project: "tienda", session: stock, reply: "Listo.")])
        w.set(stock, .waiting)
        let bench = try await HomeBench(w, size: CGSize(width: 1028, height: 500))
        w.store.openHomeReply(w.id(stock))
        #expect(await waitUntil { bench.isWriting })
        try await bench.pause(200)
        let field = bench.field
        w.store.resumeInterrupted([w.id(api)])
        #expect(await waitUntil { w.runtime(api).status == .working })
        hook(w, api, "PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "php artisan migrate --force && php artisan db:seed --class=PermisosSeeder"]])
        try await bench.pause(200)
        #expect(w.runtime(api).status == .attention && bench.field == field)
        try await bench.picture("inicio-quieto-renglones")
        // Al plegarla, crece hasta mostrarlo entero.
        w.store.homeReplies.close()
        try await bench.pause(200)
        try await bench.picture("inicio-quieto-renglones-despues")
        w.store.openHomeReply(w.id(stock))
        #expect(await waitUntil { bench.isWriting })
        try await bench.pause(200)
        #expect(bench.field.minY != field.minY)
    }

    @Test("Retomar la que estás leyendo: sigue en su lugar, pero el título ya no ofrece retomarla")
    func resumeWhileReading() async throws {
        let w = try HomeWorld([HomeWorld.Entry(project: "api", session: api, reply: "La v1 queda como estaba.", pending: true)])
        let bench = try await HomeBench(w, size: CGSize(width: 1028, height: 500))
        /// Los puntos con el color del botón principal en el renglón del título.
        func resumeButton() throws -> Int {
            let rep = try #require(Snapshot.bitmap(for: bench.host))
            bench.host.cacheDisplay(in: bench.host.bounds, to: rep)
            let scale = rep.pixelsWide / Int(bench.host.bounds.width)
            return (180 * scale..<600 * scale).filter {
                guard let color = rep.colorAt(x: $0, y: 113 * scale)?.usingColorSpace(.sRGB) else { return false }
                return color.redComponent > 0.8 && color.blueComponent < 0.5
            }.count
        }
        w.store.openHomeReply(w.id(api))
        try await bench.pause(250)
        #expect(try resumeButton() > 20)
        #expect(w.store.resumable([w.id(api)]) == [w.id(api)])
        try await bench.click(245, 120)
        #expect(await waitUntil { w.runtime(api).status == .working })
        try await bench.pause(250)
        #expect(try resumeButton() == 0)
        #expect(w.store.resumable([w.id(api)]).isEmpty && w.store.homePlaces.count(.interrupted) == 0)
        #expect(w.store.homeReplies.openId == w.id(api))
        try await bench.picture("inicio-retomada-leyendo")
    }

    @Test("Con una tarjeta desplegada nadie cambia de grupo ni de orden; las sesiones nuevas van al final")
    func holdsPlaces() throws {
        let w = try HomeWorld.busy()
        func names(_ places: HomeSessionGroups.Places) -> [[String]] {
            HomeSessionGroups.build(projects: w.store.projects, columns: 1, places: places).map { $0.items.map(\.session.name) }
        }
        let places = w.store.homePlaces, before = names(places)
        w.world.advance(60)
        hook(w, api, "Stop", ["last_assistant_message": "Listo."])
        let project = try #require(w.store.repoProjects.first { $0.name == "docs" })
        w.store.openInBackground(.claude, in: project.branches[0])
        #expect(names(places) == before.dropLast() + [before.last! + ["Claude 2"]])
        #expect(names(w.store.homePlaces)[2].first == api)
        // Una que archivaste se va.
        w.store.archive(w.id("Cambiá el hero"))
        #expect(!names(places).joined().contains("Cambiá el hero"))
    }

    @Test("Si mientras escribís pasa a pedir permiso, Enter no manda nada y el texto queda")
    func permissionWhileTyping() async throws {
        let w = try HomeWorld.busy()
        let sent = w.record(stock)
        let bench = try await HomeBench(w)
        try await bench.openReply(2)
        try await bench.type("dale")
        w.set(stock, .attention, unseen: true, notice: "Pide permiso para Bash: rm -rf storage/logs")
        try await bench.pause()
        try await bench.enter()
        try await bench.pause()
        #expect(sent().isEmpty && w.store.homeReplies.text == "dale")
        #expect(w.runtime(stock).status == .attention)
        // Podés seguir escribiendo donde estabas.
        try await bench.type(" ya")
        #expect(await waitUntil { w.store.homeReplies.text == "dale ya" })
        // No salta un aviso ni te cambia de pantalla.
        #expect(w.store.alert == nil && w.store.selection == nil)
        try await bench.picture("inicio-responder-permiso")
        // Contestado el permiso y de nuevo tu turno, sigue ahí para mandarlo.
        w.set(stock, .waiting)
        w.store.sendHomeReply()
        #expect(await waitUntil { sent().last == 13 })
    }

    @Test("A quién se le puede contestar: ni sin proceso, ni a medio escribir en la terminal, ni a Gemini, ni a una Terminal")
    func gates() throws {
        let w = try HomeWorld([
            HomeWorld.Entry(project: "a", session: "claude"), HomeWorld.Entry(project: "a", session: "gemini", kind: .gemini),
            HomeWorld.Entry(project: "a", session: "terminal", kind: .shell), HomeWorld.Entry(project: "a", session: "cerrada", reply: "Listo"),
        ])
        #expect(w.store.replyGate(w.id("claude")) == .closed)
        for name in ["claude", "gemini", "terminal"] { w.set(name, .waiting) }
        #expect(w.store.replyGate(w.id("claude")) == .open)
        #expect(w.store.replyGate(w.id("gemini")) == .unsure)
        #expect(w.store.replyGate(w.id("terminal")) == .closed)
        #expect(w.store.replyGate(w.id("cerrada")) == .closed)
        w.runtime("claude").hooksSeen = false
        #expect(w.store.replyGate(w.id("claude")) == .unsure)
        w.runtime("claude").hooksSeen = true
        // También una o dos letras: a «no» se le pegaría la respuesta («nodale»).
        w.runtime("claude").draft.type(Array("no".utf8)[...])
        #expect(w.store.replyGate(w.id("claude")) == .unsent)
        // Ninguna se abre ni recibe nada.
        #expect(w.store.reply("dale", to: Array(w.ids.values)).isEmpty)
        #expect(w.store.selection == nil && w.store.alert == nil)
    }

    @Test("Un Codex que solo avisa que terminó no recibe nada: podría estar pidiendo permiso sin que se sepa")
    func codexWithoutSignal() throws {
        let w = try HomeWorld([HomeWorld.Entry(project: "a", session: "codex", kind: .codex)])
        w.set("codex", .working)
        w.runtime("codex").turnSignal = nil
        let id = w.id("codex")
        let sent = w.record("codex")
        w.store.handle([HiveEvent(sessionId: id, source: "codex", name: "notify",
                                  payload: ["type": "agent-turn-complete", "thread-id": "c-0", "last-assistant-message": "Listo"])])
        #expect(w.runtime("codex").status == .waiting && w.runtime("codex").hooksSeen)
        #expect(w.store.replyGate(id) == .unsure)
        #expect(w.store.reply("dale", to: [id]).isEmpty && sent().isEmpty)
        #expect(ReplyToManySheet.preselected(w.store.replyCandidates).isEmpty)
        // Uno que sí manda la señal.
        w.runtime("codex").turnSignal = .done
        #expect(w.store.replyGate(id) == .open)
    }

    @Test("El botón de la tarjeta: responder si se puede, seguir si dejaste algo, leer si está cerrada, nada si trabaja o pide permiso")
    func actions() {
        #expect(HomeCardAction.of(gate: .open, hasReply: false, hasDraft: false) == .reply)
        #expect(HomeCardAction.of(gate: .permission, hasReply: true, hasDraft: true) == .resume)
        #expect(HomeCardAction.of(gate: .closed, hasReply: true, hasDraft: false) == .read)
        #expect(HomeCardAction.of(gate: .closed, hasReply: false, hasDraft: false) == nil)
        for gate in [ReplyGate.permission, .paused, .working] { #expect(HomeCardAction.of(gate: gate, hasReply: true, hasDraft: false) == nil) }
    }

    @Test("Un borrador por sesión: sobrevive a cambiar de tarjeta y a salir del Inicio, y avisa antes de reiniciar")
    func drafts() throws {
        let w = try HomeWorld.busy()
        let replies = w.store.homeReplies
        w.store.openHomeReply(w.id(stock))
        replies.text = "para la primera"
        w.store.openHomeReply(w.id("Cambiá el hero"))
        #expect(replies.text.isEmpty && replies.hasDraft(w.id(stock)) && !replies.hasDraft(w.id("Cambiá el hero")))
        replies.text = "  \n"
        #expect(w.store.restartSummary().unsent == [stock])
        replies.close()
        #expect(replies.openId == nil && !replies.hasDraft(w.id("Cambiá el hero")))
        w.store.openHomeReply(w.id(stock))
        #expect(replies.text == "para la primera")
        // Vacía no manda nada.
        replies.text = " "
        w.store.sendHomeReply()
        #expect(replies.openId == w.id(stock) && w.store.restartSummary().unsent.isEmpty)
    }

    @Test("Un borrador de una sesión que archivaste no frena el reinicio, y vuelve si la restaurás", arguments: [false, true])
    func archivedDraft(folded: Bool) throws {
        let w = try HomeWorld([HomeWorld.Entry(project: "a", session: "Uno", reply: "Listo.")])
        w.set("Uno", .waiting)
        w.store.openHomeReply(w.id("Uno"))
        w.store.homeReplies.text = "a medias"
        if folded { w.store.homeReplies.close() }
        #expect(w.store.restartSummary().unsent == ["Uno"] && w.store.isBusyForRestart)
        w.store.archive(w.id("Uno"))
        #expect(w.store.restartSummary().unsent.isEmpty && !w.store.isBusyForRestart)
        w.store.unarchive(w.id("Uno"))
        #expect(w.store.restartSummary().unsent == ["Uno"])
    }

    @Test("Desplegada ocupa dos columnas si entra, y su grupo no salta de fila")
    func layout() throws {
        func cards(_ block: HomeLayout.Block) -> [[Int]] { HomeLayout.lines(block).map { $0.map(\.card) } }
        #expect(cards(.init(span: 3, cards: 5)) == [[0, 1, 2], [3, 4]])
        #expect(cards(.init(span: 3, cards: 3, expanded: 0)) == [[0, 1], [2]])
        #expect(cards(.init(span: 3, cards: 3, expanded: 2)) == [[0, 1], [2]])
        #expect(HomeLayout.lines(.init(span: 3, cards: 1, expanded: 0))[0][0].span == 2)
        #expect(HomeLayout.lines(.init(span: 1, cards: 2, expanded: 0)).map { $0[0].span } == [1, 1])
        #expect(HomeLayout.lines(.init(span: 2, cards: 0)).isEmpty)

        let w = try HomeWorld.busy()
        func spans(_ expanded: String?) -> [[Int]] {
            HomeSessionGroups.rows(w.groups, columns: 5, expanded: expanded.map(w.id)).map { $0.placements.map(\.span) }
        }
        #expect(spans(nil) == [[1, 1, 3], [2, 1], [5]])
        #expect(spans(stock) == [[1, 1, 3], [2, 1], [5]])
        #expect(spans("Plantillas") == [[1, 1, 3], [2, 2], [5]])
    }

    @Test("Pocas y muchas sesiones, a 1920 y a 1100, con una desplegada")
    func snapshots() async throws {
        let many = try HomeWorld((0..<34).map { index in
            HomeWorld.Entry(project: ["tienda", "panel", "api", "landing", "correo", "mapas"][index % 6], session: "Tarea \(index + 1): \(["revisá los pagos", "actualizá la guía", "agregá filtros"][index % 3])",
                            kind: [SessionKind.claude, .codex, .grok][index % 3], reply: "Listo, quedó en la rama y los tests pasan.")
        })
        for index in 0..<16 {
            let name = try #require(many.ids.keys.first { $0.hasPrefix("Tarea \(index + 1):") })
            many.set(name, index < 9 ? .waiting : index < 15 ? .working : .attention, unseen: index % 2 == 0, notice: index == 15 ? "Pide permiso para Bash: npm publish" : nil)
        }
        let few = try HomeWorld([HomeWorld.Entry(project: "tienda", session: stock, reply: "Listo."), HomeWorld.Entry(project: "api", session: "Claude 1", reply: "Hecho.")])
        few.set(stock, .waiting, unseen: true)
        for (world, name, label) in [(many, try #require(many.ids.keys.first { $0.hasPrefix("Tarea 4:") }), "muchas"), (few, stock, "pocas")] {
            world.log(name, [(.assistant, HomeWorld.longReply)])
            for (width, size) in [(CGFloat(1848), "1920"), (1028, "1100")] {
                let bench = try await HomeBench(world, size: CGSize(width: width, height: 1000))
                try await bench.picture("inicio-\(label)-\(size)")
                world.store.openHomeReply(world.id(name))
                #expect(await waitUntil { bench.isWriting && world.store.homeReplies.answerHeight > 200 })
                try await bench.picture("inicio-\(label)-\(size)-responder")
            }
        }
    }
}
