import Foundation

/// Si una lista que crece por abajo (el Historial) tiene que acompañar lo que llega o quedarse quieta
/// porque estás leyendo más arriba.
public struct ReadingPosition: Equatable, Sendable {
    /// Lo que llegue lleva la lista al final.
    public private(set) var followsEnd = true
    /// Cuánto falta para el final.
    public private(set) var distanceToEnd = Double.infinity
    /// El final está a la vista.
    public var isAtEnd: Bool { distanceToEnd <= Self.tolerance }
    /// Se acaba de pedir ir al final y las filas todavía se están midiendo.
    private var isArriving = false
    private var top = 0.0
    /// Hasta acá se considera que estás al final (menos que un paso de la rueda).
    static let tolerance = 24.0

    public init() {}

    /// Cambió lo que se ve. `top`: dónde empieza; `distanceToEnd`: cuánto falta para el final; `byHand`: lo
    /// estás moviendo vos ahora mismo. Que crezca lo de abajo aleja el final sin que te hayas movido: solo
    /// subir deja de acompañar. Yendo al final, las filas se van midiendo y todo se corre solo: ahí cuenta
    /// nada más lo que hacés a mano.
    public mutating func moved(top newTop: Double, distanceToEnd newDistance: Double, byHand: Bool = false) {
        distanceToEnd = newDistance
        if isAtEnd {
            followsEnd = true
        } else if newTop < top - 0.5, byHand || !isArriving {
            stay()
        }
        top = newTop
    }

    /// Fuiste a un mensaje puntual (una búsqueda): se queda ahí, salvo que resulte ser el final.
    public mutating func stay() {
        followsEnd = false
        isArriving = false
    }

    /// Pediste ver lo último.
    public mutating func follow() {
        followsEnd = true
        isArriving = true
    }

    /// Las filas ya se midieron: desde acá, subir es tuyo.
    public mutating func arrived() { isArriving = false }

    /// Cuántos mensajes llegaron después del último que viste. Las divisorias no cuentan. Si ese ya no está
    /// (se reemplazó por su copia del transcript, con otro ID), vale su fecha.
    public static func newMessages(in entries: [HistoryEntry], after seen: HistoryEntry?) -> Int {
        guard let seen else { return 0 }
        let messages = entries.filter { $0.role != .marker || $0.id == seen.id }
        if let index = messages.lastIndex(where: { $0.id == seen.id }) { return messages.count - index - 1 }
        return messages.filter { $0.date > seen.date }.count
    }
}
