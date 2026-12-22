import AppKit
import HiveCore
import SwiftUI

/// La pestaña que se está arrastrando.
struct TabDrag: Equatable {
    let id: UUID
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
    /// Dónde está cada pestaña, dentro de la tira entera.
    @ObservationIgnored var frames: [UUID: CGRect] = [:]
    /// Cuánto mide la etiqueta de cada rama. Vacío si no se muestran.
    @ObservationIgnored var labels: [UUID: CGFloat] = [:]
    /// Una vista del mismo tamaño que la tira, para llegar al desplazamiento de AppKit: el de SwiftUI no
    /// se puede mover de a poco en macOS 14.
    @ObservationIgnored weak var anchor: NSView?
    @ObservationIgnored private var tabs: [TabStrip.Tab] = []
    /// Cancelaste con Escape: lo que queda del gesto, hasta soltar el botón, no hace nada.
    @ObservationIgnored private var isCancelled = false
    @ObservationIgnored private var escapeMonitor: Any?
    @ObservationIgnored private var edgeScroll: Task<Void, Never>?

    /// Cambiaron las pestañas. Si se fue la que arrastrabas, no queda nada que mover.
    func tabsChanged(_ tabs: [TabStrip.Tab]) {
        self.tabs = tabs
        let ids = Set(tabs.map(\.id)), branches = Set(tabs.map(\.branch))
        frames = frames.filter { ids.contains($0.key) }
        labels = labels.filter { branches.contains($0.key) }
        if let drag, !ids.contains(drag.id) { cancelDrag() }
        follow()
    }

    // MARK: Arrastrar

    /// El puntero se movió con el botón apretado. `start` y `pointer`, desde el borde izquierdo de lo que se
    /// ve de la tira.
    func dragged(_ id: UUID, start: CGFloat, pointer: CGFloat) {
        guard !isCancelled else { return }
        if drag == nil {
            guard let frame = frames[id], tabs.contains(where: { $0.id == id }) else { return }
            drag = TabDrag(id: id, grab: visible.lowerBound + start - frame.minX, start: start,
                           widths: frames.mapValues(\.width), labels: labels, pointer: pointer)
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                MainActor.assumeIsolated { self?.cancelDrag() }
                return nil
            }
        }
        drag?.pointer = pointer
        follow()
        scrollNearEdge()
    }

    /// Soltaste: el lugar donde queda entre las pestañas que hay ahora (pudo abrirse o cerrarse alguna
    /// mientras la arrastrabas), o nil si no hay nada que mover.
    func drop(among tabs: [TabStrip.Tab]) -> (id: UUID, index: Int)? {
        tabsChanged(tabs)
        defer { endGesture() }
        return drag.map { ($0.id, $0.target) }
    }

    /// Escape, o el sistema cortó el gesto: todo queda como estaba.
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
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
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
/// hace que la rueda del mouse la mueva de costado.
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
        private var wheelMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
            observer = nil
            wheelMonitor = nil
            guard window != nil, let clip = enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip,
                                                              queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.strip?.scrolled() }
            }
            wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated { self?.wheel(event) ?? false } ? nil : event
            }
        }

        /// La rueda de un mouse es vertical y no tiene fases; el trackpad (y Shift con la rueda, que llega de
        /// costado) ya mueve la tira solo.
        func wheel(_ event: NSEvent) -> Bool {
            guard event.window === window, event.phase.isEmpty, event.momentumPhase.isEmpty,
                  event.scrollingDeltaX == 0, event.scrollingDeltaY != 0,
                  let scroll = enclosingScrollView, scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil))
            else { return false }
            return strip?.scroll(by: TabStrip.wheelDelta(event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                                                         visible: scroll.bounds.width)) ?? false
        }
    }
}
