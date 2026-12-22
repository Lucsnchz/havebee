import Foundation
import HiveCore

/// Claude en pausa por el límite de uso: cuándo se libera y qué se avisa.
extension AppStore {
    /// Cada cuántos segundos se relee lo que informa Claude (la hora puede llegar un rato después del corte).
    static let pauseRefresh = 10

    func pause(_ rt: SessionRuntime) {
        let now = environment.now()
        let directory = sessionContext(rt.sessionId).map { $0.project.directory(for: $0.branch) }
        let pause = UsagePause(since: now, usage: usageReading(rt.sessionId),
                               autoContinues: environment.agents.claudeContinuesAfterLimit(directory: directory ?? ""))
        setStatus(rt, .paused, notify: pause.text(now: now, calendar: environment.calendar))
        rt.pause = pause
        rt.pauseTicks = 0
    }

    /// Un segundo más en pausa.
    func tickPause(_ rt: SessionRuntime, now: Date) {
        guard var pause = rt.pause else { return }
        rt.pauseTicks += 1
        guard rt.pauseTicks.isMultiple(of: Self.pauseRefresh) else { return }
        pause.update(usageReading(rt.sessionId))
        rt.pause = pause
        // «mañana 9:30» pasa a ser «hoy 9:30».
        let text = pause.text(now: now, calendar: environment.calendar)
        if rt.statusNotice != text { rt.statusNotice = text }
        // Si sigue sola no hay nada que hacer: se ve «En pausa» y listo. Si no, que lo sepas, una vez.
        if rt.pauseTicks == Self.pauseRefresh, !pause.resumesAlone, !isFocused(rt.sessionId) {
            postNotification(rt.sessionId, body: text, status: .paused)
        }
    }

    private func usageReading(_ id: UUID) -> UsageSnapshot? {
        UsageReader.claude(usageFile: environment.paths.usageDir.appendingPathComponent("\(id.uuidString).json"))
    }
}
