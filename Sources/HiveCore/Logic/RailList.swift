import CoreGraphics
import Foundation

/// Las cuentas de la lista de proyectos del riel: dónde va cada ícono y en qué lugar cae el que estás arrastrando.
public enum RailList {
    public static let rowHeight: CGFloat = 56
    static let spacing: CGFloat = 8
    static let dividerHeight: CGFloat = 1
    /// De un proyecto al siguiente.
    private static let step = rowHeight + spacing

    public struct Placement: Equatable, Sendable {
        /// Dónde empieza cada proyecto, en el orden en que se ven.
        public var rows: [CGFloat] = []
        /// El divisor entre los fijados y el resto.
        public var divider: CGFloat?
        /// «Fijar acá»: ocupa el lugar del primer fijado mientras arrastrás y no hay ninguno.
        public var pinHere: CGFloat?
        public var height: CGFloat = 0
    }

    /// Los fijados, el divisor y los demás.
    public static func place(pinned: Int, others: Int, dragging: Bool) -> Placement {
        var placement = Placement()
        var y: CGFloat = 0
        func next(_ height: CGFloat) -> CGFloat {
            defer { y += height + spacing }
            return y
        }
        placement.rows = (0..<pinned).map { _ in next(rowHeight) }
        if pinned == 0, dragging { placement.pinHere = next(rowHeight) }
        if placement.pinHere != nil || (pinned > 0 && others > 0) { placement.divider = next(dividerHeight) }
        placement.rows += (0..<others).map { _ in next(rowHeight) }
        placement.height = max(0, y - spacing)
        return placement
    }

    /// Un lugar donde puede caer el que se arrastra, y a qué altura quedaría.
    public struct Place: Equatable, Sendable {
        public let slot: ProjectOrdering.Slot
        public let y: CGFloat
    }

    public static func places(for id: UUID, in projects: [Project], by ordering: ProjectOrdering) -> [Place] {
        ordering.slots(for: id, in: projects).compactMap { slot in
            let items = ordering.arrange(ordering.placing(projects, id: id, at: slot)).filter { $0.group != .scratch }
            guard let row = items.firstIndex(where: { $0.id == id }) else { return nil }
            let pinned = items.filter { $0.group == .pinned }.count
            return Place(slot: slot, y: place(pinned: pinned, others: items.count - pinned, dragging: true).rows[row])
        }
    }

    /// Cuánto baja la lista al aparecer «Fijar acá», si sale de `home`.
    public static func shift(home: ProjectOrdering.Slot, among places: [Place]) -> CGFloat {
        guard !home.pinned, places.filter(\.slot.pinned).count == 1 else { return 0 }
        return place(pinned: 0, others: 1, dragging: true).rows[0] - place(pinned: 0, others: 1, dragging: false).rows[0]
    }

    /// Dónde cae el ícono que se arrastra. `y`: a qué altura lo tenés; `current`: dónde caía hasta recién;
    /// `shift`: cuánto bajó la lista al empezar.
    public static func slot(at y: CGFloat, home: ProjectOrdering.Slot, current: ProjectOrdering.Slot, shift: CGFloat,
                            among places: [Place]) -> ProjectOrdering.Slot {
        guard let from = places.first(where: { $0.slot == home })?.y, let last = places.map(\.y).max() else { return home }
        // Menos de medio lugar es el pulso, no un arrastre.
        let start = from - shift
        guard abs(y - start) >= step / 2 else { return home }
        var y = y
        if shift > 0 {
            // La lista bajó y el ícono quedó debajo del puntero, sobre otro proyecto: cuenta desde su lugar nuevo,
            // y la diferencia se achica hasta que en las puntas cae donde lo ves.
            let rest = y > start ? (last - y) / (last - start) : start > 0 ? y / start : 1
            y += shift * max(0, rest)
        }
        // Primero, de qué lado del divisor está su centro. Al fijarlo, el divisor baja y le deja su lugar.
        let others = places.filter(\.slot.pinned).count - 1
        let divider = step * CGFloat(max(1, current.pinned ? others + 1 : others))
        let pinned = y + rowHeight / 2 < divider
        return places.filter { $0.slot.pinned == pinned }.min { abs($0.y - y) < abs($1.y - y) }?.slot ?? home
    }
}
