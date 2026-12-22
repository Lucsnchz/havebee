import Foundation

/// El aviso de un turno de Codex que terminó, mientras su señal dice otra cosa. Con otro pedido en cola pasa de un
/// turno al siguiente sin dejar de decir que trabaja: ese aviso no quiere decir que ahora te toque a vos. Espera acá
/// hasta que la señal diga que terminó.
public struct HeldTurnEnd: Sendable {
    public let outcome: AgentEventOutcome
    private let arrivedAt: Date
    private var doneAt: Date?

    /// Hasta cuándo un aviso es el del turno que acaba de terminar: los dos salen a la vez, en cualquier orden.
    static let fresh: TimeInterval = 1
    /// Cuánto se espera el del último turno, que puede venir después de la señal.
    static let grace: TimeInterval = 3

    public init(_ outcome: AgentEventOutcome, at now: Date) {
        self.outcome = outcome
        arrivedAt = now
    }

    /// Si el aviso de un turno que terminó tiene que esperar. Sin señal (un Codex viejo) es lo único que hay. Uno que
    /// se cortó no avisa: el que llega entonces es de un turno anterior.
    public static func waits(after signal: AgentSignal.State?) -> Bool {
        switch signal {
        case .working, .blocked, .error: true
        case .idle, .done, nil: false
        }
    }

    /// Llegó una señal nueva. Verdadero si ya se puede contar que terminó.
    public mutating func heard(_ signal: AgentSignal.State, at now: Date) -> Bool {
        switch signal {
        case .done:
            guard now.timeIntervalSince(arrivedAt) > Self.fresh else { return true }
            doneAt = now
        case .working, .blocked: doneAt = nil
        case .idle, .error: break
        }
        return false
    }

    /// El aviso del último turno no llegó: vale el que hay.
    public func isOverdue(at now: Date) -> Bool {
        doneAt.map { now.timeIntervalSince($0) >= Self.grace } ?? false
    }
}
