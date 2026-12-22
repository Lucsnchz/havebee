import Foundation
import HiveCore

/// Claude en pausa por el límite de uso: cuándo se libera, si sigue solo y qué se avisa.
extension AppStore {
    /// Cada cuántos segundos se relee lo que informa Claude (la hora puede llegar un rato después del corte).
    static let pauseRefresh = 10
    /// Cuánto se espera a que Claude siga solo después de que se liberó el límite.
    static let resumeGrace = 300

    func pause(_ rt: SessionRuntime) {
        let now = environment.now()
        let directory = sessionContext(rt.sessionId).map { $0.project.directory(for: $0.branch) }
        let pause = UsagePause(since: now, usage: claudeUsage(now: now),
                               autoContinues: environment.agents.claudeContinuesAfterLimit(directory: directory ?? ""))
        setStatus(rt, .paused, notify: pause.text(now: now, calendar: environment.calendar))
        rt.pause = pause
        rt.pauseTicks = 0
        rt.releasedTicks = 0
        rt.pauseTold = false
    }

    /// Un segundo más en pausa, con la Mac despierta. El límite es de la cuenta, así que suelen pausarse juntas: el
    /// uso, que está en un archivo por sesión, se lee una sola vez para todas.
    func tickPauses(now: Date) {
        lazy var usage = claudeUsage(now: now)
        for rt in runtimes.values where rt.status == .paused { tickPause(rt, now: now) { usage } }
    }

    private func tickPause(_ rt: SessionRuntime, now: Date, usage: () -> UsageSnapshot?) {
        guard var pause = rt.pause else { return }
        rt.pauseTicks += 1
        if rt.pauseTicks.isMultiple(of: Self.pauseRefresh) {
            pause.update(usage())
            showPause(pause, of: rt, now: now)
        }
        // Se liberó y Claude no siguió: con la espera apagada no va a seguir nunca, y si podía seguir
        // solo y no lo hizo, tampoco lo dice. No alcanza con mirar la hora: al despertar la Mac hay que
        // darle un rato.
        guard let release = pause.releasesAt, now >= release else { return }
        rt.releasedTicks += 1
        guard rt.releasedTicks >= (pause.mayResumeAlone ? Self.resumeGrace : Self.pauseRefresh) else { return }
        endPause(rt, String(localized: "El límite ya se liberó: escribile para seguir."))
    }

    /// Lo que dice Claude de su espera.
    func quotaWaitChanged(_ change: QuotaWaitChange, in rt: SessionRuntime) {
        guard var pause = rt.pause else { return }
        switch change {
        case .needsEnter:
            endPause(rt, String(localized: "El límite ya se liberó: apretá Enter para seguir."))
        case .cancelled:
            let now = environment.now()
            if let release = pause.releasesAt, now >= release {
                endPause(rt, String(localized: "El límite ya se liberó: escribile para seguir."))
                return
            }
            pause.stopWaiting()
            // Lo que ya se avisó decía otra cosa.
            if pause.text(now: now, calendar: environment.calendar) != rt.statusNotice { rt.pauseTold = false }
            showPause(pause, of: rt, now: now)
        }
    }

    private func showPause(_ pause: UsagePause, of rt: SessionRuntime, now: Date) {
        rt.pause = pause
        // «mañana 9:30» pasa a ser «hoy 9:30».
        let text = pause.text(now: now, calendar: environment.calendar)
        if rt.statusNotice != text { rt.statusNotice = text }
        // Si sigue sola no hay nada que hacer: se ve «En pausa» y listo. Si no, que lo sepas, una vez.
        guard !pause.resumesAlone, !rt.pauseTold else { return }
        rt.pauseTold = true
        if !isOnScreen(rt.sessionId) { postNotification(rt.sessionId, body: text, status: .paused) }
    }

    /// Ahora te toca a vos. La tarea sigue a medias: si salís sin seguirla, se retoma al reabrir.
    private func endPause(_ rt: SessionRuntime, _ text: String) {
        setStatus(rt, .waiting, notify: text, recordWork: false)
        rt.statusNotice = text
    }

    /// El límite es de la cuenta: lo puede haber informado otra sesión de Claude después que esta.
    private func claudeUsage(now: Date) -> UsageSnapshot? {
        let readings = projects.flatMap(\.allSessions).filter { $0.kind == .claude }.compactMap {
            UsageReader.claude(usageFile: environment.paths.usageDir.appendingPathComponent("\($0.id.uuidString).json"))
        }
        return UsageSnapshot.account(readings, now: now)
    }
}
