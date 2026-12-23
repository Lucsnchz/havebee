import Foundation
import HiveCore

/// El aviso al pasar el 90 % de un límite de uso (lo llama `UsageMonitor` con cada lectura).
extension AppStore {
    /// Este aviso no es de una sesión: tocarlo solo trae la app al frente.
    static let usageNotificationId = UUID(uuidString: "A0C0C0A0-0000-4000-8000-000000000002")!
    static let usageWarningsKey = "usageWarnings"

    func warnAboutUsage(_ accounts: [UsageSnapshot]) {
        guard !isShuttingDown else { return }
        for account in accounts { lastUsage[account.agent] = account }
        let now = environment.now()
        let saved = UsageWarnings(saved: environment.defaults.dictionary(forKey: Self.usageWarningsKey) as? [String: Double] ?? [:])
        var warnings = saved
        // Si el agente ya está en pausa por ese límite, lo dice su sesión: queda anotado sin otro aviso.
        let paused = Set(runtimes.values.filter { $0.status == .paused }.map(\.kind))
        // Un solo aviso con todo: dos con el mismo id se pisarían.
        let lines = accounts.flatMap { account in
            warnings.due(account, now: now).filter { !paused.contains(account.agent) || !UsagePause.canStop($0) }
                .map { Self.usageWarning($0, of: account.agent, now: now, calendar: environment.calendar) }
        }
        if warnings != saved { environment.defaults.set(warnings.saved, forKey: Self.usageWarningsKey) }
        guard !lines.isEmpty else { return }
        environment.notifier.post(sessionId: Self.usageNotificationId, title: String(localized: "Estás cerca del límite de uso"), subtitle: "",
                                  body: lines.joined(separator: "\n"), kind: .info)
    }

    /// «Claude: usaste el 92 % del límite de 5 horas, se reinicia hoy 15:45.»
    static func usageWarning(_ limit: UsageLimit, of agent: SessionKind, now: Date, calendar: Calendar) -> String {
        let (used, name) = (Int(limit.usedPercent.rounded()), UsageAccountRow.limitName(limit.windowMinutes))
        guard let resets = limit.resetsAt else { return String(localized: "\(agent.defaultName): usaste el \(used) % del \(name).") }
        let reset = UsageReader.resetText(resets, now: now, calendar: calendar)
        return String(localized: "\(agent.defaultName): usaste el \(used) % del \(name), \(reset).", comment: "Claude: usaste el 92 % del límite de 5 horas, se reinicia hoy 15:45.")
    }
}
