import Foundation
import HiveCore
import Testing
@testable import HiveKit

@MainActor
@Suite("Store: aviso al pasar el 90 % de un límite")
struct StoreUsageWarningsTests {
    func usage(_ agent: SessionKind, _ percent: Double, minutes: Int = 300, in hours: Double, at now: Date) -> UsageSnapshot {
        UsageSnapshot(agent: agent, contextPercent: nil, limits: [
            UsageLimit(windowMinutes: minutes, usedPercent: percent, resetsAt: now.addingTimeInterval(hours * 3600)),
        ], updatedAt: now)
    }

    @Test("Un solo aviso con todo lo que pasó del 90 %, que no se repite ni al reabrir la app")
    func warnsOnce() throws {
        let world = TestWorld()
        let store = world.makeStore()
        store.warnAboutUsage([usage(.claude, 80, in: 2, at: world.now)])
        #expect(world.notifier.posts.isEmpty)

        let accounts = [usage(.claude, 92.6, in: 2, at: world.now), usage(.codex, 95, minutes: 10080, in: 80, at: world.now)]
        store.warnAboutUsage(accounts)
        let post = try #require(world.notifier.posts.last)
        #expect(world.notifier.posts.count == 1)
        #expect(post.title == "Estás cerca del límite de uso" && post.kind == .info)
        let resets = [2.0, 80].map { UsageReader.resetText(world.now.addingTimeInterval($0 * 3600), now: world.now) }
        #expect(post.body == """
        Claude: usaste el 93 % del límite de 5 horas, \(resets[0]).
        Codex: usaste el 95 % del límite semanal, \(resets[1]).
        """)

        store.warnAboutUsage(accounts)
        world.makeStore().warnAboutUsage(accounts)
        #expect(world.notifier.posts.count == 1)
        // No marca ninguna sesión, y tocarlo no abre ni cambia nada.
        #expect(world.badge == nil)
        let selection = store.selection
        store.openFromNotification(AppStore.usageNotificationId)
        #expect(store.selection == selection && store.alert == nil)
    }

    @Test("Sale de lo que lee el monitor de uso, con el dato más nuevo de cada cuenta")
    func fromMonitor() async throws {
        let w = AgentNoticeWorld()
        let (session, _) = try w.open(.claude)
        try w.reportUsage(session, fiveHours: (94, 2))
        let monitor = UsageMonitor(interval: 3600)
        monitor.attach(w.store)
        #expect(await waitUntil(timeout: 10) { !w.world.notifier.posts.isEmpty })
        #expect(w.world.notifier.posts.first?.body.hasPrefix("Claude: usaste el 94 % del límite de 5 horas, se reinicia ") == true)
        monitor.refresh()
        #expect(await waitUntil(timeout: 10) { monitor.sessions.count == 1 })
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(w.world.notifier.posts.count == 1)
    }
}
