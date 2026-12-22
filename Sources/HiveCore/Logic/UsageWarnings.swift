import Foundation

/// El aviso único al pasar el 90 % de un límite de uso: uno por ventana, aunque se reabra la app.
public struct UsageWarnings: Equatable, Sendable {
    static let threshold: Double = 90

    /// Por cada límite ya avisado («claude-300»), cuándo se reinicia su ventana (segundos desde 1970).
    public private(set) var saved: [String: Double]

    public init(saved: [String: Double] = [:]) {
        self.saved = saved
    }

    /// Los límites de una cuenta que hay que avisar ahora. Quedan anotados: la próxima vez no salen.
    public mutating func due(_ usage: UsageSnapshot, now: Date) -> [UsageLimit] {
        // Las ventanas que ya se reiniciaron no hacen falta más.
        saved = saved.filter { $0.value > now.timeIntervalSince1970 }
        return usage.activeLimits(now: now).filter { limit in
            // Sin fecha de reinicio no se sabe si es la misma ventana: avisaría a cada rato.
            guard limit.usedPercent >= Self.threshold, let resetsAt = limit.resetsAt?.timeIntervalSince1970 else { return false }
            let key = "\(usage.agent.rawValue)-\(limit.windowMinutes ?? 0)"
            // La fecha puede venir con unos segundos de diferencia; otra ventana, con una entera.
            let sameWindow = Double(limit.windowMinutes ?? 60) * 60 / 2
            if let warned = saved[key], abs(warned - resetsAt) < sameWindow { return false }
            saved[key] = resetsAt
            return true
        }
    }
}
