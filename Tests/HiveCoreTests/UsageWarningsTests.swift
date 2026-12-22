import Foundation
import Testing
@testable import HiveCore

@Suite("Aviso único al pasar el 90 % de un límite de uso")
struct UsageWarningsTests {
    let now = Date.reference

    func usage(_ agent: SessionKind = .claude, _ limits: (minutes: Int?, percent: Double, resetsIn: TimeInterval?)...) -> UsageSnapshot {
        UsageSnapshot(agent: agent, contextPercent: nil, limits: limits.map { limit in
            UsageLimit(windowMinutes: limit.minutes, usedPercent: limit.percent, resetsAt: limit.resetsIn.map(now.addingTimeInterval))
        }, updatedAt: now)
    }

    @Test("Avisa desde el 90 %, una vez por ventana y por límite")
    func oncePerWindow() {
        var warnings = UsageWarnings()
        #expect(warnings.due(usage(.claude, (300, 89.9, 3600), (10080, 50, 86_400)), now: now).isEmpty)
        #expect(warnings.due(usage(.claude, (300, 90, 3600), (10080, 50, 86_400)), now: now).map(\.windowMinutes) == [300])
        // Sigue subiendo, y la fecha se corre unos segundos: es la misma ventana.
        #expect(warnings.due(usage(.claude, (300, 97, 3640), (10080, 91, 86_400)), now: now).map(\.windowMinutes) == [10080])
        #expect(warnings.due(usage(.claude, (300, 100, 3600), (10080, 99, 86_400)), now: now).isEmpty)
        // El mismo límite de otra IA es otra cuenta.
        #expect(warnings.due(usage(.codex, (300, 95, 3600)), now: now).count == 1)
    }

    @Test("En la ventana siguiente vuelve a avisar")
    func nextWindow() {
        var warnings = UsageWarnings()
        #expect(warnings.due(usage(.claude, (300, 95, 3600)), now: now).count == 1)
        #expect(warnings.due(usage(.claude, (300, 95, 3600 + 5 * 3600)), now: now.addingTimeInterval(4 * 3600)).count == 1)
    }

    @Test("Al reabrir la app en la misma ventana no se repite; lo vencido no se guarda para siempre")
    func persisted() {
        var warnings = UsageWarnings()
        _ = warnings.due(usage(.claude, (300, 95, 3600), (10080, 95, 86_400)), now: now)
        var reopened = UsageWarnings(saved: warnings.saved)
        #expect(reopened.due(usage(.claude, (300, 96, 3600), (10080, 95, 86_400)), now: now.addingTimeInterval(60)).isEmpty)
        _ = reopened.due(usage(.claude, (10080, 95, 86_400)), now: now.addingTimeInterval(7200))
        #expect(reopened.saved.keys.sorted() == ["claude-10080"])
    }

    @Test("Sin fecha de reinicio, o con una ventana que ya terminó, no avisa")
    func unknownWindow() {
        var warnings = UsageWarnings()
        #expect(warnings.due(usage(.codex, (300, 95, nil), (10080, 95, -60)), now: now).isEmpty)
        #expect(warnings.saved.isEmpty)
    }
}
