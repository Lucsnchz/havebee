import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// Anota lo que se mandaría.
private final class PingServer: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private let offline: Bool

    init(offline: Bool = false) { self.offline = offline }

    var urls: [URL] { lock.withLock { requests.compactMap(\.url) } }
    var ids: [String] {
        urls.compactMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { requests.append(request) }
        if offline { throw AccountAPIError.offline }
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

/// Una Mac con sus ajustes, que se borran al terminar. El reloj arranca un día a las 12 (UTC).
@MainActor
private final class StatsMac {
    static let endpoint = URL(string: "https://havebee.test/downloads/ping")!
    private let suite = "hive-stats-\(UUID().uuidString)"
    let defaults: UserDefaults
    let server: PingServer
    var now = Date(timeIntervalSince1970: 1_797_940_800)

    init(offline: Bool = false) {
        defaults = UserDefaults(suiteName: suite)!
        server = PingServer(offline: offline)
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    /// Abrir Havebee.
    func open(connected: Bool = true) -> UsageStats {
        let stats = UsageStats(defaults: defaults, transport: server, now: { [weak self] in self?.now ?? .distantPast })
        if connected { stats.connect(to: Self.endpoint, version: "0.2.0") }
        return stats
    }

    func pass(hours: Double) { now += hours * 3600 }
}

@MainActor
@Suite("Estadísticas anónimas")
struct UsageStatsTests {
    @Test("La primera vez no manda nada hasta que lo sabés; con «Entendido» avisa en el momento")
    func asksFirst() async {
        let mac = StatsMac(), stats = mac.open()
        #expect(stats.showsNotice && stats.isEnabled)
        await stats.used()?.value
        stats.noticeAppeared()
        await stats.used()?.value
        #expect(mac.server.urls.isEmpty && mac.defaults.string(forKey: UsageStats.idKey) == nil)

        stats.answerNotice(send: true)
        #expect(!stats.showsNotice)
        await untilSent(mac, 1)
        #expect(mac.server.urls.first?.path == "/downloads/ping")
        #expect(!mac.open().showsNotice)
    }

    @Test("«No enviar»: no sale nada, ni ese día ni después, ni al volver a abrir")
    func refused() async {
        let mac = StatsMac(), stats = mac.open()
        stats.noticeAppeared()
        stats.answerNotice(send: false)
        for _ in 0..<3 {
            await stats.used()?.value
            await mac.open().used()?.value
            mac.pass(hours: 24)
        }
        #expect(mac.server.urls.isEmpty && !stats.showsNotice && !mac.open().showsNotice)
        #expect(mac.defaults.string(forKey: UsageStats.idKey) == nil)
    }

    @Test("Si el aviso estuvo a la vista y no contestaste, empieza al otro día; si nunca se vio, no")
    func ignoredNotice() async {
        let seen = StatsMac(), stats = seen.open()
        stats.noticeAppeared()
        seen.pass(hours: 24)
        await stats.used()?.value
        #expect(seen.server.urls.count == 1 && stats.showsNotice)

        let unseen = StatsMac(), hidden = unseen.open()
        unseen.pass(hours: 72)
        await hidden.used()?.value
        #expect(unseen.server.urls.isEmpty)
    }

    @Test("Una vez por día aunque la uses todo el día o la abras muchas veces, siempre con el mismo número")
    func oncePerDay() async {
        let mac = StatsMac(), stats = mac.open()
        stats.answerNotice(send: true)
        await untilSent(mac, 1)
        for _ in 0..<5 {
            await stats.used()?.value
            await mac.open().used()?.value
            mac.pass(hours: 1)
        }
        #expect(mac.server.urls.count == 1)

        // Quedó abierta de un día para el otro.
        mac.pass(hours: 12)
        await stats.used()?.value
        await stats.used()?.value
        await mac.open().used()?.value
        #expect(mac.server.urls.count == 2 && Set(mac.server.ids).count == 1)
    }

    @Test("Sin conexión no insiste: prueba al otro día")
    func offline() async {
        let mac = StatsMac(offline: true), stats = mac.open()
        stats.answerNotice(send: true)
        await untilSent(mac, 1)
        await stats.used()?.value
        #expect(mac.server.urls.count == 1)
        mac.pass(hours: 24)
        await stats.used()?.value
        #expect(mac.server.urls.count == 2)
    }

    @Test("Apagarlo en Ajustes corta los avisos y borra el número; al prenderlo de nuevo es otro")
    func switchedOff() async {
        let mac = StatsMac(), stats = mac.open()
        stats.answerNotice(send: true)
        await untilSent(mac, 1)
        stats.setEnabled(false)
        #expect(mac.defaults.string(forKey: UsageStats.idKey) == nil)
        mac.pass(hours: 24)
        await stats.used()?.value
        #expect(mac.server.urls.count == 1 && !mac.open().isEnabled)

        stats.setEnabled(true)
        await untilSent(mac, 2)
        #expect(Set(mac.server.ids).count == 2)
        // Apagar y prender el mismo día no suma otro aviso.
        stats.setEnabled(false)
        stats.setEnabled(true)
        await stats.used()?.value
        #expect(mac.server.urls.count == 2)
    }

    @Test("Solo avisa la app de verdad, y al lado de donde busca actualizaciones")
    func onlyTheRealApp() {
        let app = URL(fileURLWithPath: "/Applications/Havebee.app"), feed = "https://havebee.com/downloads/appcast.xml"
        let info: [String: Any] = ["CFBundleIdentifier": "com.lucianosanchez.hive", "SUFeedURL": feed]
        #expect(UsageStats.endpoint(info: info, bundle: app, environment: [:])?.absoluteString == "https://havebee.com/downloads/ping")
        #expect(UsageStats.endpoint(info: info, bundle: URL(fileURLWithPath: "/x/.build/debug/Hive"), environment: [:]) == nil)
        #expect(UsageStats.endpoint(info: info, bundle: app, environment: ["HIVE_HOME": "/tmp/prueba"]) == nil)
        #expect(UsageStats.endpoint(info: ["CFBundleIdentifier": "com.lucianosanchez.hive.prueba", "SUFeedURL": feed],
                                    bundle: app, environment: [:]) == nil)
        #expect(UsageStats.endpoint(info: ["CFBundleIdentifier": "com.lucianosanchez.hive"], bundle: app, environment: [:]) == nil)
        #expect(!UsageStats.shared.isAvailable && !UsageStats.shared.showsNotice, "Los tests no avisan")
    }

    @Test("Sin conectar no muestra ni manda nada")
    func notConnected() async {
        let mac = StatsMac(), stats = mac.open(connected: false)
        stats.setEnabled(true)
        await stats.used()?.value
        #expect(!stats.isAvailable && !stats.showsNotice && mac.server.urls.isEmpty)
    }

    @Test("Ni el número ni el ajuste viajan con la cuenta")
    func staysHere() {
        let keys = [UsageStats.enabledKey, UsageStats.idKey, UsageStats.lastDayKey, UsageStats.noticeDayKey, UsageStats.answeredKey]
        #expect(Set(keys).isDisjoint(with: AppStore.syncedSettings))
    }

    @Test("El aviso se ve entero en la ventana, y que estuvo a la vista queda anotado", arguments: [HiveLayout.compact, .tree])
    func noticeInWindow(layout: HiveLayout) async throws {
        let daily = try DailyWorld()
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, ""), (.aqua, "-claro")] {
            let mac = StatsMac(), stats = mac.open()
            let bench = try await WindowBench(daily, layout: layout, appearance: appearance, size: CGSize(width: 1280, height: 800), stats: stats)
            try bench.snapshot("estadisticas-aviso-\(layout.rawValue)\(suffix)")
            #expect(mac.defaults.string(forKey: UsageStats.noticeDayKey) == "2026-12-22")
        }
    }

    @Test("El ajuste está en Privacidad, solo en la app de verdad")
    func setting() async throws {
        let mac = StatsMac(), preferences = SnapshotDefaults(), folder = TempDir("hive-stats-ajustes")
        func height(_ stats: UsageStats) -> CGFloat {
            NSHostingView(rootView: SettingsPrivacyPane(dataFolder: folder.url, stats: stats).frame(width: 540)).fittingSize.height
        }
        let without = height(mac.open(connected: false)), with = height(mac.open())
        #expect(with > without + 60, "Sin el ajuste mide \(without); con él, \(with)")
        let reps = await Snapshot.render(SettingsPrivacyPane(dataFolder: folder.url, stats: mac.open()),
                                         size: CGSize(width: 540, height: with), name: "estadisticas-ajuste", defaults: preferences.defaults)
        #expect(reps.count == 2)
    }

    /// `setEnabled` manda sin devolver la tarea.
    private func untilSent(_ mac: StatsMac, _ count: Int) async {
        for _ in 0..<200 where mac.server.urls.count < count { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(mac.server.urls.count == count)
    }
}
