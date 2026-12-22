import AppKit
import HiveCore
import Observation

/// El aviso anónimo de uso: uno por día, si no lo apagaste (en `docs/README.es.md`, «Datos»). Antes del
/// primero la app cuenta qué manda. Sin `connect` (con `swift run` o en los tests) no manda ni muestra nada.
@MainActor
@Observable
public final class UsageStats {
    public static let shared = UsageStats()

    /// No viajan con la cuenta: cada computadora tiene su número y elige.
    static let enabledKey = "usageStatsEnabled"
    static let idKey = "usageStatsId"
    static let lastDayKey = "usageStatsLastDay"
    static let noticeDayKey = "usageStatsNoticeDay"
    static let answeredKey = "usageStatsNoticeAnswered"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let transport: HTTPTransport
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var version = ""
    @ObservationIgnored private var endpoint: URL?
    /// Hasta cuándo no hay nada que revisar: `used` se llama con cada tecla.
    @ObservationIgnored private var quietUntil = Date.distantPast

    public private(set) var isAvailable = false
    public private(set) var isEnabled: Bool
    /// Todavía no contestaste el aviso de qué se manda.
    public private(set) var showsNotice = false

    init(defaults: UserDefaults = .standard, transport: HTTPTransport = URLSessionTransport(), now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.transport = transport
        self.now = now
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    /// A dónde avisa esta copia, al lado de donde busca actualizaciones. Nil si no es la app de verdad: `swift run`,
    /// una copia de prueba con otro identificador o con otra carpeta de datos (`HIVE_HOME`).
    static func endpoint(info: [String: Any]?, bundle: URL, environment: [String: String]) -> URL? {
        guard bundle.pathExtension == "app", info?["CFBundleIdentifier"] as? String == "com.lucianosanchez.hive",
              environment["HIVE_HOME"]?.isEmpty ?? true,
              let feed = (info?["SUFeedURL"] as? String).flatMap(URL.init(string:)), feed.scheme == "https" else { return nil }
        return feed.deletingLastPathComponent().appendingPathComponent("ping")
    }

    public func connectIfReal(_ bundle: Bundle = .main) {
        guard let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let endpoint = Self.endpoint(info: bundle.infoDictionary, bundle: bundle.bundleURL,
                                           environment: ProcessInfo.processInfo.environment) else { return }
        connect(to: endpoint, version: version)
    }

    func connect(to endpoint: URL, version: String) {
        self.endpoint = endpoint
        self.version = version
        isAvailable = true
        showsNotice = isEnabled && !defaults.bool(forKey: Self.answeredKey)
    }

    /// Estás usando Havebee: si hoy todavía no avisó, avisa. El día se anota antes de mandar, así que sin conexión
    /// no se reintenta hasta mañana.
    @discardableResult
    public func used() -> Task<Void, Never>? {
        let now = now()
        guard let endpoint, isEnabled, now >= quietUntil else { return nil }
        let today = UsagePing.day(now)
        guard mayStart(today) else { return nil }
        quietUntil = Self.nextDay(after: now)
        guard defaults.string(forKey: Self.lastDayKey) != today else { return nil }
        defaults.set(today, forKey: Self.lastDayKey)
        let request = UsagePing(id: identifier(), version: version).request(to: endpoint)
        return Task { [transport] in _ = try? await transport.send(request) }
    }

    /// Nada sale antes de que lo sepas: hace falta «Entendido», o que el aviso haya estado a la vista un día anterior.
    private func mayStart(_ today: String) -> Bool {
        if defaults.bool(forKey: Self.answeredKey) { return true }
        guard let shown = defaults.string(forKey: Self.noticeDayKey) else { return false }
        return shown < today
    }

    private static func nextDay(after date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.dateInterval(of: .day, for: date)?.end ?? date
    }

    /// Se crea recién con el primer aviso.
    private func identifier() -> UUID {
        if let saved = defaults.string(forKey: Self.idKey).flatMap(UUID.init(uuidString:)) { return saved }
        let id = UUID()
        defaults.set(id.uuidString, forKey: Self.idKey)
        return id
    }

    // MARK: - El aviso y el ajuste

    func noticeAppeared() {
        guard defaults.string(forKey: Self.noticeDayKey) == nil else { return }
        defaults.set(UsagePing.day(now()), forKey: Self.noticeDayKey)
    }

    /// «Entendido» o «No enviar».
    func answerNotice(send: Bool) { setEnabled(send) }

    /// Al apagarlo también se borra el número.
    func setEnabled(_ on: Bool) {
        isEnabled = on
        defaults.set(on, forKey: Self.enabledKey)
        defaults.set(true, forKey: Self.answeredKey)
        showsNotice = false
        quietUntil = .distantPast
        if on { used() } else { defaults.removeObject(forKey: Self.idKey) }
    }
}
