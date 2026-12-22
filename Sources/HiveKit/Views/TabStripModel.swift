import AppKit
import HiveCore
import SwiftUI

/// La pestaña que se está arrastrando.
struct TabDrag: Equatable {
    let id: UUID
    /// Dónde estaba al empezar, dentro de la tira entera, y su ✕ si la agarraste de ahí.
    let home: CGRect
    let cross: CGRect?
    /// Dónde la agarraste, desde su borde izquierdo.
    let grab: CGFloat
    /// Dónde estaba el puntero al empezar, desde el borde izquierdo de lo que se ve de la tira.
    let start: CGFloat
    /// Los anchos al empezar: mientras arrastrás no cambian, así nada tiembla debajo del puntero.
    let widths: [UUID: CGFloat]
    let labels: [UUID: CGFloat]
    var pointer: CGFloat
    /// Su borde izquierdo, dentro de la tira entera.
    var x: CGFloat = 0
    /// El lugar donde caería, contado sin ella.
    var target = 0
    /// Ya pasó por otro lugar, aunque después haya vuelto al suyo.
    var hasMoved = false

    /// Las pestañas como quedarían si la soltaras ahora.
    func order(_ tabs: [TabStrip.Tab]) -> [TabStrip.Tab] {
        guard let mine = tabs.first(where: { $0.id == id }) else { return tabs }
        var order = tabs.filter { $0.id != id }
        order.insert(mine, at: min(target, order.count))
        return order
    }
}

/// Lo que pasa en la tira de pestañas mientras la usás: la pestaña que se arrastra y el desplazamiento.
/// El arrastre es un gesto propio y no el del sistema (`onDrag`), que está pensado para sacar cosas
/// afuera: la pestaña sigue al puntero, las demás le hacen lugar y se guarda una sola vez, al soltar.
@Observable @MainActor
final class TabStripModel {
    private(set) var drag: TabDrag?
    /// De qué lados hay más pestañas de las que se ven.
    private(set) var hasMore: (left: Bool, right: Bool) = (false, false)
    /// Las que no se ven (`TabStrip.hidden`).
    private(set) var hidden: Set<UUID> = []
    /// No entran todas, ni siquiera con todo el lugar para ellas: hace falta la lista.
    private(set) var overflows = false
    /// Con todos los títulos enteros todavía sobra lugar para el nombre entero del **+**.
    private(set) var hasSpare = false
    /// Dónde está cada pestaña, dentro de la tira entera.
    @ObservationIgnored var frames: [UUID: CGRect] = [:] {
        didSet { look() }
    }
    /// Dónde está la ✕ de la pestaña que tiene el puntero encima.
    @ObservationIgnored var crosses: [UUID: CGRect] = [:]
    /// La tira entera, medida desde lo que se ve, y cuánto se ve.
    @ObservationIgnored private var strip = CGRect.zero
    @ObservationIgnored private var viewport: CGFloat = 0
    /// Cuánto mide la etiqueta de cada rama. Vacío si no se muestran.
    @ObservationIgnored var labels: [UUID: CGFloat] = [:]
    /// Una vista del mismo tamaño que la tira, para llegar al desplazamiento de AppKit: el de SwiftUI no
    /// se puede mover de a poco en macOS 14.
    @ObservationIgnored weak var anchor: NSView?
    /// Qué hacer con un clic de la rueda en una pestaña.
    @ObservationIgnored var middleClick: (UUID) -> Void = { _ in }
    @ObservationIgnored private var middlePressed: UUID?
    @ObservationIgnored private var tabs: [TabStrip.Tab] = []
    /// Cancelaste con Escape: lo que queda del gesto, hasta soltar el botón, no hace nada.
    @ObservationIgnored private var isCancelled = false
    @ObservationIgnored private var edgeScroll: Task<Void, Never>?
    @ObservationIgnored private var revealing: Task<Void, Never>?

    /// Cambiaron las pestañas. Si se fue la que arrastrabas, no queda nada que mover.
    func tabsChanged(_ tabs: [TabStrip.Tab]) {
        self.tabs = tabs
        let ids = Set(tabs.map(\.id)), branches = Set(tabs.map(\.branch))
        frames = frames.filter { ids.contains($0.key) }
        labels = labels.filter { branches.contains($0.key) }
        if let drag, !ids.contains(drag.id) { cancelDrag() }
        follow()
    }

    // MARK: Lo que se ve

    /// Se desplazó o cambió de tamaño. `strip`: la tira entera, desde lo que se ve (nil: no cambió).
    /// `viewport`: el ancho de lo que se ve. `full`: el que habría para las pestañas sin el botón de la lista ni el nombre
    /// entero del **+**.
    func measured(strip: CGRect? = nil, viewport: CGFloat, full: CGFloat) {
        let strip = strip ?? self.strip
        self.strip = strip
        self.viewport = viewport
        // Contra el ancho sin el botón: si no, al aparecer y achicar la tira se prendería y apagaría solo.
        // Mientras arrastrás no cambia: partir un tramo suma una etiqueta, y el botón taparía la última pestaña.
        let overflows = drag == nil ? strip.width > full + 0.5 : self.overflows
        if self.overflows != overflows { self.overflows = overflows }
        // Con el nombre puesto las pestañas llegan justo hasta acá si no entran: la cuenta da lo mismo con él y sin él.
        let name = NewSessionButton.width(whole: true) - NewSessionButton.width(whole: false)
        let hasSpare = drag == nil ? strip.width < full - name - 1 : self.hasSpare
        if self.hasSpare != hasSpare { self.hasSpare = hasSpare }
        look()
    }

    /// Anota solo lo que cambió: esto corre en cada paso del desplazamiento.
    private func look() {
        guard viewport > 0 else { return }
        let more = (left: strip.minX < -1, right: strip.maxX > viewport + 1)
        if hasMore != more { hasMore = more }
        let hidden = TabStrip.hidden(frames, visible: -strip.minX...(viewport - strip.minX))
        if self.hidden != hidden { self.hidden = hidden }
    }

    /// Corre la tira para que se vea una pestaña entera. La sigue medio segundo: a una recién creada le puede
    /// faltar acomodarse, y el botón de la lista puede aparecer después.
    func reveal(_ id: UUID, animated: Bool) {
        revealing?.cancel()
        revealing = Task { [weak self] in
            let start = ContinuousClock.now
            var last = start
            while !Task.isCancelled, last - start < .milliseconds(500), let self {
                let now = ContinuousClock.now
                if self.drag == nil, let frame = self.frames[id] {
                    let delta = TabStrip.reveal(frame, visible: self.visible)
                    // En cada paso, una parte de lo que falta: frena al llegar.
                    let part = animated && abs(delta) > 1 ? 1 - exp(-((now - last) / .milliseconds(45))) : 1
                    self.scroll(by: delta * part)
                }
                last = now
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    /// Moviste la tira vos, con la rueda, el trackpad o arrastrando: se deja de buscar la pestaña elegida.
    func stopRevealing() { revealing?.cancel() }

    // MARK: Clic con la rueda

    /// Cuenta si la apretás y la soltás en la misma pestaña, como un clic común. SwiftUI no tiene uno propio.
    /// `x` es desde el comienzo de la tira. Devuelve true si se ocupó.
    func middleButton(down: Bool, x: CGFloat) -> Bool {
        guard drag == nil else { return false }
        let tab = frames.first { $0.value.minX <= x && x < $0.value.maxX }?.key
        guard down else {
            defer { middlePressed = nil }
            guard let tab, tab == middlePressed else { return false }
            middleClick(tab)
            return true
        }
        middlePressed = tab
        return tab != nil
    }

    // MARK: Arrastrar

    /// El puntero se movió con el botón apretado. `start` y `pointer`, desde el comienzo de lo que se ve de la
    /// tira.
    func dragged(_ id: UUID, start: CGPoint, pointer: CGPoint) {
        guard !isCancelled else { return }
        if drag == nil {
            guard let frame = frames[id], tabs.contains(where: { $0.id == id }) else { return }
            stopRevealing()
            let cross = crosses[id].flatMap { $0.contains(inStrip(start)) ? $0 : nil }
            drag = TabDrag(id: id, home: frame, cross: cross, grab: inStrip(start).x - frame.minX, start: start.x,
                           widths: frames.mapValues(\.width), labels: labels, pointer: pointer.x)
        }
        drag?.pointer = pointer.x
        follow()
        scrollNearEdge()
    }

    /// Lo que hay que hacer con la pestaña al soltarla.
    enum Drop: Equatable {
        case move(to: Int)
        /// No cambió de lugar y la soltaste encima: era un clic con el mouse en movimiento, en la pestaña o en
        /// la ✕.
        case click, close
    }

    /// Soltaste en `pointer`. El lugar es entre las pestañas que hay ahora: pudo abrirse o cerrarse alguna
    /// mientras la arrastrabas. Nil si no hay nada que hacer.
    func drop(at pointer: CGPoint, among tabs: [TabStrip.Tab]) -> Drop? {
        tabsChanged(tabs)
        defer { endGesture() }
        guard let drag else { return nil }
        guard tabs.firstIndex(where: { $0.id == drag.id }) == drag.target else { return .move(to: drag.target) }
        // Igual que un botón: hay que soltar donde apretaste. Si te arrepentiste de moverla, la ✕ no archiva.
        if let cross = drag.cross { return !drag.hasMoved && cross.contains(inStrip(pointer)) ? .close : nil }
        return drag.home.contains(inStrip(pointer)) ? .click : nil
    }

    /// Un punto de lo que se ve, dentro de la tira entera.
    private func inStrip(_ point: CGPoint) -> CGPoint {
        CGPoint(x: visible.lowerBound + point.x, y: point.y - strip.minY)
    }

    /// Escape cancela. Devuelve true si se ocupó: desde que empezás a arrastrar hasta que soltás el botón, así
    /// apretarlo de nuevo no sigue hasta la terminal, donde frenaría al agente.
    func escape() -> Bool {
        guard drag != nil || isCancelled else { return false }
        cancelDrag()
        return true
    }

    /// Escape, o se fue la pestaña: todo queda como estaba.
    func cancelDrag() {
        guard drag != nil else { return }
        isCancelled = true
        stopDragging()
    }

    /// Se soltó el botón.
    func endGesture() {
        stopDragging()
        isCancelled = false
    }

    private func stopDragging() {
        drag = nil
        edgeScroll?.cancel()
        edgeScroll = nil
    }

    /// Pone la pestaña debajo del puntero, sin salirse de lo que se ve, y busca dónde caería.
    private func follow() {
        guard var next = drag, let mine = tabs.first(where: { $0.id == next.id }) else { return }
        let width = next.widths[next.id] ?? 0
        let others = tabs.filter { $0.id != next.id }
        let widths = others.map { next.widths[$0.id] ?? frames[$0.id]?.width ?? 0 }
        let end = min(TabStrip.place(others + [mine], widths: widths + [width], labels: next.labels).width, visible.upperBound)
        next.x = max(0, visible.lowerBound, min(visible.lowerBound + next.pointer - next.grab, end - width))
        next.target = TabStrip.target(x: next.x, of: mine, width: width, others: others, widths: widths, labels: next.labels)
        if tabs.firstIndex(of: mine) != next.target { next.hasMoved = true }
        if next != drag { drag = next }
    }

    // MARK: Desplazar

    /// Lo que se ve de la tira.
    private var visible: ClosedRange<CGFloat> {
        guard let anchor, let clip = anchor.enclosingScrollView?.contentView else { return 0...0 }
        let rect = anchor.convert(clip.bounds, from: clip)
        return rect.minX...rect.maxX
    }

    /// Corre la tira. Devuelve false si ya estaba en el borde.
    @discardableResult
    func scroll(by delta: CGFloat) -> Bool {
        guard let scroll = anchor?.enclosingScrollView, let content = scroll.documentView else { return false }
        let clip = scroll.contentView
        let x = min(max(clip.bounds.minX + delta, 0), max(0, content.frame.width - clip.bounds.width))
        guard x != clip.bounds.minX else { return false }
        clip.scroll(to: NSPoint(x: x, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
        return true
    }

    /// La tira se movió: la pestaña que se arrastra sigue debajo del puntero.
    func scrolled() { follow() }

    /// Cerca de un borde la tira avanza sola, aunque no muevas el puntero.
    private func scrollNearEdge() {
        guard edgeScroll == nil, edgeStep != 0 else { return }
        edgeScroll = Task { [weak self] in
            while !Task.isCancelled, let self, self.scroll(by: self.edgeStep) {
                self.follow()
                try? await Task.sleep(for: .milliseconds(16))
            }
            if !Task.isCancelled { self?.edgeScroll = nil }
        }
    }

    /// Cero si la llevás para el otro lado: agarrar una pestaña que está contra el borde no mueve la tira.
    private var edgeStep: CGFloat {
        guard let drag else { return 0 }
        let step = TabStrip.edgeStep(pointer: drag.pointer, visible: visible.upperBound - visible.lowerBound)
        return (drag.pointer - drag.start) * step > 0 ? step : 0
    }
}

/// Va detrás de las pestañas, con su mismo tamaño: le da a `TabStripModel` el desplazamiento de la tira y
/// hace que la rueda del mouse la mueva de costado, que apretarla sobre una pestaña cuente como un clic y que
/// Escape cancele un arrastre.
struct TabStripAnchor: NSViewRepresentable {
    let strip: TabStripModel

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.strip = strip
        strip.anchor = view
    }

    final class AnchorView: NSView {
        weak var strip: TabStripModel?
        private var observer: NSObjectProtocol?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            if let monitor { NSEvent.removeMonitor(monitor) }
            observer = nil
            monitor = nil
            guard window != nil, let clip = enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip,
                                                              queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.strip?.scrolled() }
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .otherMouseDown, .otherMouseUp]) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
            }
        }

        /// Escape, y del mouse solo lo que pasa sobre la tira de esta ventana, sin una hoja encima. Devuelve
        /// true si se ocupó.
        func handle(_ event: NSEvent) -> Bool {
            if event.type == .keyDown { return event.keyCode == 53 && strip?.escape() == true }
            guard event.window === window, window?.attachedSheet == nil, let scroll = enclosingScrollView,
                  scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) else { return false }
            if event.type == .scrollWheel { return wheel(event, visible: scroll.bounds.width) }
            guard event.buttonNumber == 2 else { return false }
            return strip?.middleButton(down: event.type == .otherMouseDown, x: convert(event.locationInWindow, from: nil).x) ?? false
        }

        /// La rueda de un mouse es vertical y no tiene fases; el trackpad (y Shift con la rueda, que llega de
        /// costado) ya mueve la tira solo.
        private func wheel(_ event: NSEvent, visible: CGFloat) -> Bool {
            // La inercia no cuenta como moverla: puede venir de antes de que eligieras la pestaña.
            if event.momentumPhase.isEmpty, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 { strip?.stopRevealing() }
            guard event.phase.isEmpty, event.momentumPhase.isEmpty, event.scrollingDeltaX == 0, event.scrollingDeltaY != 0
            else { return false }
            return strip?.scroll(by: TabStrip.wheelDelta(event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                                                         visible: visible)) ?? false
        }
    }
}
