import Foundation
import HiveCore

/// El aviso al pasar el 90 % de un límite de uso (lo llama `UsageMonitor` con cada lectura).
extension AppStore {
    /// Este aviso no es de una sesión: tocarlo solo trae la app al frente.
    static let usageNotificationId = UUID(uuidString: "A0C0C0A0-0000-4000-8000-000000000002")!
    static let usageWarningsKey = "usageWarnings"

    func warnAboutUsage(_ accounts: [UsageSnapshot]) {
        guard !isShuttingDown else { return }
        let now = environment.now()
        var warnings = UsageWarnings(saved: environment.defaults.dictionary(forKey: Self.usageWarningsKey) as? [String: Double] ?? [:])
        // Un solo aviso con todo: dos con el mismo id se pisarían.
        let lines = accounts.flatMap { account in
            warnings.due(account, now: now).map { Self.usageWarning($0, of: account.agent, now: now, calendar: environment.calendar) }
        }
        guard !lines.isEmpty else { return }
        environment.defaults.set(warnings.saved, forKey: Self.usageWarningsKey)
        environment.notifier.post(sessionId: Self.usageNotificationId, title: "Estás cerca del límite de uso", subtitle: "",
                                  body: lines.joined(separator: "\n"), kind: .info)
    }

    /// «Claude: usaste el 92 % del límite de 5 horas, se reinicia hoy 15:45.»
    static func usageWarning(_ limit: UsageLimit, of agent: SessionKind, now: Date, calendar: Calendar) -> String {
        // «El límite semanal» → «del límite semanal».
        let name = UsageAccountRow.windowName(limit.windowMinutes).dropFirst(3)
        let reset = limit.resetsAt.map { ", " + UsageReader.resetText($0, now: now, calendar: calendar) } ?? ""
        return "\(agent.defaultName): usaste el \(Int(limit.usedPercent.rounded())) % del \(name)\(reset)."
    }
}
