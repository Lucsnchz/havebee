import Foundation

/// Lo que avisa Claude cuando su espera del límite no termina como se esperaba. (Cuando sigue solo no
/// hace falta mirarlo: manda su propio pedido y la sesión vuelve a trabajar.)
public enum QuotaWaitChange: Equatable, Sendable {
    /// El límite se liberó con la Mac dormida: Claude espera un Enter.
    case needsEnter
    /// Dejó de esperar: no va a seguir solo.
    case cancelled

    init?(notificationType: String) {
        switch notificationType {
        case "quota_auto_resume_stale": self = .needsEnter
        case "quota_auto_resume_disabled": self = .cancelled
        default: return nil
        }
    }
}

/// Claude llegó al límite de uso en mitad de una tarea: hasta cuándo queda en pausa y si después
/// sigue solo. Claude espera y retoma por su cuenta, salvo que falte más de un día o que lo hayas
/// apagado en su configuración; con una API key no espera, y ahí tampoco informa sus límites.
public struct UsagePause: Codable, Equatable, Sendable {
    public let since: Date
    /// Cuándo se libera; nil si no se sabe (no se inventa: en la terminal lo dice Claude).
    public private(set) var releasesAt: Date?
    private var autoContinues: Bool
    /// Elegiste algo en el menú que abre Claude al llegar al límite.
    private var menuAnswered = false

    /// Desde acá un límite cuenta como el que frenó el turno: lo último que informó Claude puede ser de
    /// un instante antes de llegar al 100 %.
    static let exhaustedPercent: Double = 95
    static let longestWait: TimeInterval = 24 * 3600

    public init(since: Date, usage: UsageSnapshot?, autoContinues: Bool) {
        self.since = since
        self.autoContinues = autoContinues
        update(usage)
    }

    /// Con lo último que informó Claude. Al liberarse el límite deja de informarlo: lo que ya se sabía
    /// queda, salvo que otro esté agotado del todo.
    public mutating func update(_ usage: UsageSnapshot?) {
        let limits = (usage?.activeLimits(now: since) ?? []).filter(Self.canStop)
        let full = limits.filter { $0.usedPercent >= 99 }
        // Con dos agotados manda el último en liberarse. Con dos cerca y ninguno lleno, no se sabe cuál fue.
        let candidates = full.isEmpty && limits.count > 1 ? [] : (full.isEmpty ? limits : full)
        let dates = candidates.compactMap(\.resetsAt)
        guard releasesAt == nil || !full.isEmpty, dates.count == candidates.count, let last = dates.max() else { return }
        releasesAt = last
    }

    /// Si ese límite puede ser el que frenó el turno.
    public static func canStop(_ limit: UsageLimit) -> Bool { limit.usedPercent >= exhaustedPercent }

    /// Claude dejó de esperar: no va a seguir solo.
    public mutating func stopWaiting() {
        autoContinues = false
        menuAnswered = false
    }

    /// Apretaste Enter en la terminal: quizás elegiste en el menú de Claude que espere y siga solo.
    public mutating func answerMenu() { menuAnswered = true }

    /// Sigue solo cuando se libera (lo decide Claude al llegar al límite, no al ir acercándose la hora).
    public var resumesAlone: Bool {
        guard autoContinues, let releasesAt else { return false }
        return releasesAt.timeIntervalSince(since) <= Self.longestWait
    }

    /// Puede que siga solo, aunque no se lo pueda prometer: hay que darle un rato antes de decir que no siguió.
    public var mayResumeAlone: Bool { resumesAlone || menuAnswered }

    /// «Llegaste al límite de uso. Se libera hoy 15:45 y Claude sigue solo.»
    public func text(now: Date, calendar: Calendar = .current) -> String {
        guard let releasesAt else {
            // Con una API key no hay hora ni espera: es cuestión de reintentar.
            return autoContinues
                ? String(localized: "Llegaste al límite de uso. Fijate en la terminal cuándo se libera; si no lo dice, reintentá en un rato.")
                : String(localized: "Llegaste al límite de uso. Fijate en la terminal cuándo se libera y ahí escribile; si no lo dice, reintentá en un rato.")
        }
        let when = UsageReader.dayAndTime(releasesAt, now: now, calendar: calendar)
        if resumesAlone { return String(localized: "Llegaste al límite de uso. Se libera \(when) y Claude sigue solo.") }
        return menuAnswered ? String(localized: "Llegaste al límite de uso. Se libera \(when). Si Claude no sigue solo, escribile.")
            : String(localized: "Llegaste al límite de uso. Se libera \(when): ahí escribile para seguir.")
    }
}
