import Foundation

/// Dos sesiones de un proyecto a la vista, una al lado de la otra. Cuál tiene el teclado no se guarda acá: es la
/// elegida (`HiveState.selection`).
public struct SessionPair: Codable, Equatable, Sendable {
    public enum Side: Sendable, CaseIterable { case left, right }

    public var left: UUID
    public var right: UUID

    public init(left: UUID, right: UUID) {
        self.left = left
        self.right = right
    }

    public subscript(side: Side) -> UUID { side == .left ? left : right }

    public func side(of id: UUID) -> Side? { id == left ? .left : id == right ? .right : nil }

    public func contains(_ id: UUID) -> Bool { side(of: id) != nil }

    /// La que está al lado de `id`.
    public func other(than id: UUID) -> UUID? {
        switch side(of: id) {
        case .left: right
        case .right: left
        case nil: nil
        }
    }

    /// El par con `new` en el lugar de `old`.
    public func replacing(_ old: UUID, with new: UUID) -> SessionPair {
        SessionPair(left: left == old ? new : left, right: right == old ? new : right)
    }
}

extension Project {
    /// Las que pueden ir en un panel: ni archivadas, ni en otra computadora.
    var sessionsForPanes: [Session] { activeSessions.filter { $0.elsewhere == nil && $0.sentAway == nil } }

    public func canShowBeside(_ id: UUID) -> Bool { sessionsForPanes.contains { $0.id == id } }

    /// Si las dos siguen acá para verse juntas.
    public func canShow(_ pair: SessionPair) -> Bool {
        pair.left != pair.right && canShowBeside(pair.left) && canShowBeside(pair.right)
    }

    /// La que se pone al lado de `id` si no elegiste ninguna: la última que usaste.
    public func sessionToShowBeside(_ id: UUID) -> UUID? {
        sessionsForPanes.filter { $0.id != id }.max { $0.recency < $1.recency }?.id
    }
}

/// El ancho de cada panel con dos sesiones a la vista.
public struct PaneSplit: Equatable, Sendable {
    /// Menos que esto y lo que escribe un agente no se lee.
    public static let minPane = 420.0
    public static let divider = 9.0

    public let left: Double
    public let right: Double

    /// Nil si no entran los dos. `fraction`: la parte del lugar que le toca al de la izquierda.
    public init?(width: Double, fraction: Double) {
        let space = (width - Self.divider).rounded(.down)
        guard space >= Self.minPane * 2 else { return nil }
        left = min(max((space * fraction).rounded(), Self.minPane), space - Self.minPane)
        right = space - left
    }

    /// Qué parte le toca al de la izquierda después de mover el divisor `offset` puntos.
    public func fraction(movedBy offset: Double) -> Double {
        let space = left + right
        return min(max(left + offset, Self.minPane), space - Self.minPane) / space
    }
}
