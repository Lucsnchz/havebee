import Foundation
import Testing
@testable import HiveCore

@Suite("Claude en pausa por el límite de uso")
struct UsagePauseTests {
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Argentina/Buenos_Aires")!
        return calendar
    }()
    let now = Date.reference // lunes 21 de septiembre, 11:13

    /// Los límites como los informa Claude: porcentaje usado y horas hasta que se reinicia.
    func usage(fiveHours: (Double, Double)? = nil, week: (Double, Double)? = nil) -> UsageSnapshot {
        let limits = [(300, fiveHours), (10080, week)].compactMap { minutes, limit in
            limit.map { UsageLimit(windowMinutes: minutes, usedPercent: $0.0, resetsAt: now.addingTimeInterval($0.1 * 3600)) }
        }
        return UsageSnapshot(agent: .claude, contextPercent: 40, limits: limits, updatedAt: now)
    }

    func pause(_ usage: UsageSnapshot?, autoContinues: Bool = true) -> UsagePause {
        UsagePause(since: now, usage: usage, autoContinues: autoContinues)
    }

    @Test("Con el límite de 5 horas dice cuándo se libera y que sigue solo")
    func fiveHours() {
        let pause = pause(usage(fiveHours: (100, 2.5), week: (60, 90)))
        #expect(pause.releasesAt == now.addingTimeInterval(2.5 * 3600))
        #expect(pause.resumesAlone)
        #expect(pause.text(now: now, calendar: calendar) == "Llegaste al límite de uso. Se libera hoy 13:43 y Claude sigue solo.")
    }

    @Test("No promete que sigue solo si falta más de un día o si lo apagaste en Claude")
    func staysStopped() {
        let week = pause(usage(fiveHours: (30, 2), week: (100, 72)))
        #expect(!week.resumesAlone)
        #expect(week.text(now: now, calendar: calendar) == "Llegaste al límite de uso. Se libera el jueves 11:13: ahí escribile para seguir.")
        // Claude lo decidió al llegar al límite: cuando falta menos de un día sigue sin esperar.
        #expect(!week.resumesAlone)
        #expect(week.text(now: now.addingTimeInterval(50 * 3600), calendar: calendar).contains("Se libera mañana 11:13: ahí escribile"))
        let off = pause(usage(fiveHours: (100, 2.5)), autoContinues: false)
        #expect(off.text(now: now, calendar: calendar) == "Llegaste al límite de uso. Se libera hoy 13:43: ahí escribile para seguir.")
        var cancelled = pause(usage(fiveHours: (100, 2.5)))
        cancelled.stopWaiting()
        #expect(cancelled == off)
        var unknown = pause(nil)
        unknown.stopWaiting()
        #expect(unknown.text(now: now, calendar: calendar)
            == "Llegaste al límite de uso. Fijate en la terminal cuándo se libera y ahí escribile; si no lo dice, reintentá en un rato.")
        #expect(pause(usage(fiveHours: (100, 24))).resumesAlone)
        #expect(!pause(usage(week: (100, 24.1))).resumesAlone)
    }

    @Test("Si elegiste algo en el menú de Claude, puede que siga solo: no se promete, pero se le da tiempo")
    func menuAnswered() {
        var week = pause(usage(week: (100, 30)))
        #expect(!week.mayResumeAlone)
        week.answerMenu()
        #expect(week.mayResumeAlone && !week.resumesAlone)
        #expect(week.text(now: now, calendar: calendar) == "Llegaste al límite de uso. Se libera mañana 17:13. Si Claude no sigue solo, escribile.")
        week.stopWaiting()
        #expect(!week.mayResumeAlone)
        #expect(pause(usage(fiveHours: (100, 2))).mayResumeAlone)
    }

    @Test("Sin datos no inventa una hora y dice qué hacer (con una API key no la hay)", arguments: [
        nil,
        UsageSnapshot(agent: .claude, contextPercent: 40, limits: [], updatedAt: .reference),
        // Ninguno agotado: es un límite que Claude no informa (el de un modelo, por ejemplo).
        UsageSnapshot(agent: .claude, contextPercent: nil, limits: [
            UsageLimit(windowMinutes: 300, usedPercent: 40, resetsAt: Date.reference.addingTimeInterval(3600))], updatedAt: .reference),
        UsageSnapshot(agent: .claude, contextPercent: nil, limits: [
            UsageLimit(windowMinutes: 300, usedPercent: 100, resetsAt: nil)], updatedAt: .reference),
        // Una lectura vieja: esa ventana ya se reinició.
        UsageSnapshot(agent: .claude, contextPercent: nil, limits: [
            UsageLimit(windowMinutes: 300, usedPercent: 100, resetsAt: Date.reference.addingTimeInterval(-60))], updatedAt: .reference),
    ] as [UsageSnapshot?])
    func unknown(usage: UsageSnapshot?) {
        let pause = pause(usage)
        #expect(pause.releasesAt == nil && !pause.resumesAlone)
        #expect(pause.text(now: now, calendar: calendar) == "Llegaste al límite de uso. Fijate en la terminal cuándo se libera; si no lo dice, reintentá en un rato.")
    }

    @Test("Con dos agotados manda el último en liberarse; con dos cerca y ninguno lleno, no adivina")
    func severalLimits() {
        #expect(pause(usage(fiveHours: (100, 2), week: (99.4, 20))).releasesAt == now.addingTimeInterval(20 * 3600))
        #expect(pause(usage(fiveHours: (100, 2), week: (97, 90))).releasesAt == now.addingTimeInterval(2 * 3600))
        #expect(pause(usage(fiveHours: (96, 2), week: (40, 90))).releasesAt == now.addingTimeInterval(2 * 3600))
        #expect(pause(usage(fiveHours: (96, 2), week: (97, 90))).releasesAt == nil)
    }

    @Test("Una lectura posterior completa la hora, pero nunca borra la que ya se sabía")
    func updates() {
        var pause = pause(usage(fiveHours: (80, 2)))
        #expect(pause.releasesAt == nil)
        pause.update(usage(fiveHours: (100, 2)))
        #expect(pause.releasesAt == now.addingTimeInterval(2 * 3600))
        pause.update(nil)
        pause.update(usage(week: (60, 90)))
        // El de 5 horas se liberó y queda el semanal cerca del tope: no era ese el que frenaba.
        pause.update(usage(week: (97, 90)))
        // Ya se liberó y empezó otra ventana.
        pause.update(usage(fiveHours: (3, 7)))
        #expect(pause.releasesAt == now.addingTimeInterval(2 * 3600))
    }
}
