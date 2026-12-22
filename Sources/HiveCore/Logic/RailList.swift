import CoreGraphics
import Foundation

/// Las cuentas de la lista de proyectos del riel: dónde va cada ícono y en qué lugar cae el que estás arrastrando.
public enum RailList {
    public static let rowHeight: CGFloat = 56
    static let spacing: CGFloat = 8
    static let dividerHeight: CGFloat = 1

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
}
