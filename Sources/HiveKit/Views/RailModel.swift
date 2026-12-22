import AppKit
import HiveCore
import Observation
import SwiftUI

/// El proyecto que se está arrastrando en el riel.
struct RailDrag: Equatable {
    let id: UUID
    /// El lugar de donde salió y todos los que puede ocupar.
    var home: ProjectOrdering.Slot
    var places: [RailList.Place]
    /// Cuánto bajó la lista al aparecer «Fijar acá».
    let shift: CGFloat
    /// Dónde estaba el ícono al empezar, en la vista, y dónde lo agarraste.
    let frame: CGRect
    let start: CGPoint
    var pointer: CGPoint
    /// Dónde va, dentro de la lista.
    var y: CGFloat = 0
    /// Donde caería si lo soltaras ahora.
    var slot: ProjectOrdering.Slot
    /// El puntero está fuera del riel: vuelve a su lugar, y soltarlo no cambia nada.
    var isOutside = false
    /// Ya pasó por otro lugar, aunque después haya vuelto al suyo.
    var hasMoved = false
}

/// Dónde está cada ícono del riel, cuál tiene el puntero encima (de ese se ve el nombre, enseguida) y cuál se está
/// arrastrando. El arrastre es un gesto propio, como el de las pestañas (`TabStripModel`): el del sistema no avisa
/// si soltás afuera.
@MainActor
@Observable
final class RailModel {
    enum Item: Hashable {
        case home
        case project(UUID)
    }

    /// El cartelito: de qué ícono es y dónde está ese ícono en la vista.
    struct Label: Equatable {
        let item: Item
        let frame: CGRect
    }

    struct Row: Equatable {
        var frame: CGRect
        /// Está en la lista que se desplaza: cuenta solo mientras se ve.
        var isListed: Bool
    }

    /// El espacio de la vista compacta entera, donde se miden los íconos y el puntero.
    nonisolated static let space = "compacta"
    /// Lo más que separa a un ícono del siguiente (del Inicio al primer proyecto, con su divisor).
    static let gap: CGFloat = 30

    nonisolated static let width: CGFloat = 72
    /// Cuánto se puede ir el puntero hacia el costado sin salirse del riel.
    private static let margin: CGFloat = 24

    private(set) var label: Label?
    private(set) var drag: RailDrag?
    /// Una vista del mismo tamaño que la lista, para llegar a su desplazamiento.
    @ObservationIgnored weak var anchor: NSView?
    @ObservationIgnored private(set) var rows: [Item: Row] = [:]
    /// El riel entero, de arriba abajo.
    @ObservationIgnored var bounds = CGRect.infinite
    /// Lo que se ve de la lista de proyectos.
    @ObservationIgnored private var viewport = CGRect.infinite
    @ObservationIgnored private var pointer: CGPoint?
    /// El que tenía el puntero encima cuando cambiaste de lugar: su nombre no te tapa lo que abriste.
    @ObservationIgnored private var seen: Item?
    /// Cancelaste con Escape: lo que queda del gesto, hasta soltar el botón, no hace nada.
    @ObservationIgnored private var isCancelled = false
    @ObservationIgnored private var edgeScroll: Task<Void, Never>?

    // MARK: El nombre

    func place(_ item: Item, _ frame: CGRect, isListed: Bool) {
        rows[item] = Row(frame: frame, isListed: isListed)
        update()
    }

    func remove(_ item: Item) {
        rows[item] = nil
        update()
    }

    func showList(_ frame: CGRect) {
        viewport = frame
        update()
    }

    /// El puntero se movió sobre el riel, o salió (nil).
    func hover(_ point: CGPoint?) {
        pointer = point
        update()
    }

    /// Abriste algo, con un clic o con el teclado. El nombre vuelve al pasar por otro ícono.
    func navigated() {
        seen = label?.item ?? seen
        update()
    }

    /// Se abrió un menú, o te fuiste a otra ventana o a otra aplicación. Vuelve cuando muevas el puntero.
    func hide() {
        hover(nil)
    }

    private func update() {
        let next = item(at: drag == nil ? pointer : nil).flatMap { item in rows[item].map { Label(item: item, frame: $0.frame) } }
        if next?.item != seen { seen = nil }
        let shown = seen == nil ? next : nil
        // Solo si cambió: mover el puntero adentro de un ícono no redibuja nada.
        if label != shown { label = shown }
    }

    private func item(at point: CGPoint?) -> Item? {
        guard let point else { return nil }
        let visible = rows.mapValues { $0.isListed ? $0.frame.intersection(viewport) : $0.frame }.filter { !$0.value.isEmpty }
        if let hit = visible.first(where: { $0.value.contains(point) }) { return hit.key }
        // En el hueco entre dos íconos sigue el nombre del que dejaste: al pasar de uno a otro no parpadea.
        guard let last = label?.item ?? seen,
              let above = visible.filter({ $0.value.maxY <= point.y }).max(by: { $0.value.maxY < $1.value.maxY }),
              let below = visible.filter({ $0.value.minY >= point.y }).min(by: { $0.value.minY < $1.value.minY }),
              [above.key, below.key].contains(last), below.value.minY - above.value.maxY <= Self.gap else { return nil }
        return last
    }

    // MARK: Arrastrar

    /// El puntero se movió con el botón apretado. `places`: de dónde sale y adónde puede ir; se pide al empezar.
    func dragged(_ id: UUID, start: CGPoint, pointer: CGPoint, places: () -> (home: ProjectOrdering.Slot, places: [RailList.Place])?) {
        guard !isCancelled else { return }
        if drag == nil {
            guard let frame = rows[.project(id)]?.frame, let (home, places) = places() else { return }
            drag = RailDrag(id: id, home: home, places: places, shift: RailList.shift(home: home, among: places),
                            frame: frame, start: start, pointer: pointer, slot: home)
            hide()
        }
        drag?.pointer = pointer
        follow()
        scrollNearEdge()
    }

    /// Lo que hay que hacer con el proyecto al soltarlo.
    enum Drop: Equatable {
        case place(ProjectOrdering.Slot)
        /// No cambió de lugar y lo soltaste encima: era un clic con el mouse en movimiento.
        case click
    }

    func drop(at pointer: CGPoint) -> Drop? {
        guard let drag else {
            endGesture()
            return nil
        }
        endGesture()
        if drag.slot != drag.home { return .place(drag.slot) }
        return !drag.hasMoved && drag.frame.contains(pointer) ? .click : nil
    }

    /// Cambiaron los proyectos mientras arrastrabas uno. nil: ese ya no está.
    func projectsChanged(_ places: (home: ProjectOrdering.Slot, places: [RailList.Place])?) {
        guard let places else { return cancelDrag() }
        drag?.home = places.home
        drag?.places = places.places
        follow()
    }

    /// Escape cancela. Devuelve true si se ocupó: desde que empezás a arrastrar hasta que soltás el botón, así
    /// apretarlo de nuevo no sigue hasta la terminal, donde frenaría al agente.
    func escape() -> Bool {
        guard drag != nil || isCancelled else { return false }
        cancelDrag()
        return true
    }

    private func cancelDrag() {
        guard drag != nil else { return }
        stopDragging()
        isCancelled = true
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

    /// Dónde está el ícono que se arrastra, en la vista.
    var dragFrame: CGRect {
        guard let drag else { return .zero }
        return CGRect(x: 0, y: viewport.minY + drag.y - visible.lowerBound, width: Self.width, height: RailList.rowHeight)
    }

    /// Si un punto de la vista está sobre el riel.
    func contains(_ point: CGPoint) -> Bool { bounds.contains(point) }

    /// Pone el ícono a la altura del puntero, sin salirse de lo que se ve, y busca dónde caería.
    private func follow() {
        guard var next = drag, let home = next.places.first(where: { $0.slot == next.home }) else { return }
        next.isOutside = !bounds.insetBy(dx: -Self.margin, dy: 0).contains(next.pointer)
        if next.isOutside {
            (next.y, next.slot) = (home.y, next.home)
        } else {
            let visible = visible, last = next.places.map(\.y).max() ?? 0
            // Pasarse de una punta de la lista cuenta; pasarse de lo que se ve, no.
            let top = visible.lowerBound <= 0 ? -CGFloat.infinity : visible.lowerBound
            let bottom = visible.upperBound >= (anchor?.bounds.height ?? 0) ? .infinity : visible.upperBound - RailList.rowHeight
            let y = max(top, min(visible.lowerBound + next.pointer.y - viewport.minY - (next.start.y - next.frame.minY), bottom))
            next.y = max(0, visible.lowerBound, min(y, visible.upperBound - RailList.rowHeight, last))
            next.slot = RailList.slot(at: y, home: next.home, current: next.slot, shift: next.shift, among: next.places)
        }
        if next.slot != next.home { next.hasMoved = true }
        if next != drag { drag = next }
    }

    /// Lo que se ve de la lista, desde su comienzo.
    private var visible: ClosedRange<CGFloat> {
        guard let anchor, let clip = anchor.enclosingScrollView?.contentView else { return 0...0 }
        let rect = anchor.convert(clip.bounds, from: clip)
        return rect.minY...rect.maxY
    }

    /// La lista se movió: el que se arrastra sigue debajo del puntero.
    func scrolled() { follow() }

    /// Cerca de un borde la lista avanza sola, aunque no muevas el puntero.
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

    /// Cero si lo llevás para el otro lado: agarrar uno que está contra el borde no mueve la lista.
    private var edgeStep: CGFloat {
        guard let drag, !drag.isOutside else { return 0 }
        let step = TabStrip.edgeStep(pointer: drag.pointer.y - viewport.minY, visible: viewport.height)
        return (drag.pointer.y - drag.start.y) * step > 0 ? step : 0
    }

    /// Corre la lista. Devuelve false si ya estaba en el borde.
    private func scroll(by delta: CGFloat) -> Bool {
        guard let scroll = anchor?.enclosingScrollView, let content = scroll.documentView else { return false }
        let clip = scroll.contentView
        let y = min(max(clip.bounds.minY + delta, 0), max(0, content.frame.height - clip.bounds.height))
        guard y != clip.bounds.minY else { return false }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
        return true
    }
}

/// Va detrás de los proyectos del riel, con su mismo tamaño: le da a `RailModel` el desplazamiento de la lista y
/// hace que Escape cancele un arrastre.
struct RailAnchor: NSViewRepresentable {
    let rail: RailModel

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.rail = rail
        rail.anchor = view
    }

    final class AnchorView: NSView {
        weak var rail: RailModel?
        private var observer: NSObjectProtocol?
        private var monitor: Any?

        /// Como la lista: de arriba hacia abajo.
        override var isFlipped: Bool { true }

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
                MainActor.assumeIsolated { self?.rail?.scrolled() }
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
            }
        }

        /// Devuelve true si se ocupó.
        func handle(_ event: NSEvent) -> Bool { event.keyCode == 53 && rail?.escape() == true }
    }
}

extension View {
    /// Un ícono del riel: le dice al modelo dónde está.
    func railRow(_ item: RailModel.Item, in rail: RailModel, isListed: Bool = false) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(RailModel.space)) } action: {
            rail.place(item, $0, isListed: isListed)
        }
        .onDisappear { rail.remove(item) }
    }
}

/// El nombre y el estado del ícono que tiene el puntero encima, a su derecha. Va por encima de las pestañas y de
/// la terminal, y no recibe clics.
struct RailLabelView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let rail: RailModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let drag = rail.drag, drag.slot.pinned != drag.home.pinned, let name = store.project(drag.id)?.name {
                bubble(name, drag.slot.pinned ? String(localized: "Soltalo para fijarlo") : String(localized: "Soltalo para dejar de fijarlo"), at: rail.dragFrame)
            } else if let label = rail.label, let (name, status, shortcut) = text(label.item) {
                bubble(name, status, shortcut: shortcut, at: label.frame)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Aparece y se va suave; de un ícono al otro cambia en el momento.
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: rail.label == nil)
        .allowsHitTesting(false)
        // Cada ícono ya lo dice.
        .accessibilityHidden(true)
    }

    private func bubble(_ name: String, _ status: String, shortcut: String? = nil, at frame: CGRect) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                Text(name)
                    .fontWeight(.semibold)
                    .truncationMode(.middle)
                if let shortcut {
                    Text(shortcut)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .font(HiveFont.body)
            Text(status)
                .font(HiveFont.secondary)
                .foregroundStyle(Theme.secondaryText)
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .hiveFloating(in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .frame(maxWidth: 360, alignment: .leading)
        .frame(height: frame.height)
        .offset(x: frame.maxX + 6, y: frame.minY)
        .transition(.opacity)
    }

    private func text(_ item: RailModel.Item) -> (name: String, status: String, shortcut: String?)? {
        switch item {
        case .home:
            let activity = store.activity(of: store.projects.flatMap(\.activeSessions))
            return (String(localized: "Inicio"), ActivityBadge.statusLine(activity), HiveCommands.Shortcut.home.description)
        case .project(let id):
            let items = store.visibleProjects
            guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
            let item = items[index]
            return (item.project.name, ActivityBadge.statusLine(store.activity(of: item.project), isActive: item.isActive),
                    HiveCommands.Shortcut.project(index)?.description)
        }
    }
}
