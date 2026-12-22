import AppKit
import HiveCore
import Observation

/// Lo que la app sabe hacer para actualizarse. La implementa el ejecutable con Sparkle; HiveKit (y
/// sus tests) no carga Sparkle, solo habla con esto.
@MainActor
public protocol AppUpdating: AnyObject {
    /// Si ahora se puede buscar (no hay otra búsqueda o instalación en curso).
    var canCheckForUpdates: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    /// Busca ya y muestra el resultado (también «Ya tenés la última versión»).
    func checkForUpdates()
    /// Avisa cada vez que cambia `canCheckForUpdates`.
    func observeCanCheck(_ change: @escaping @MainActor (Bool) -> Void)
    /// Avisa cuando una versión ya está bajada y solo falta cerrar la app (nil si esa instalación se cayó).
    /// Mientras espera, no se puede buscar otra.
    func observeReady(_ change: @escaping @MainActor (_ version: String?) -> Void)
    /// Cierra la app, instala la versión lista y la vuelve a abrir. Si la salida se cancela queda lista igual,
    /// pero ya con la orden de reabrir la app: mejor preguntar antes de llamarlo.
    func installAndRelaunch()
}

/// La versión que el updater bajó sola y retiene para que elijas cuándo reiniciar. Si no hacés nada, se
/// instala igual al cerrar la app.
@MainActor
public final class ReadyUpdate {
    public private(set) var version: String?
    /// Se puede llamar más de una vez, si la salida se cancela.
    private var installer: (() -> Void)?
    private var onChange: (@MainActor (String?) -> Void)?

    public init() {}

    /// Avisa cada vez que cambia, y enseguida si ya hay una.
    public func observe(_ change: @escaping @MainActor (String?) -> Void) {
        onChange = change
        if let version { change(version) }
    }

    public func hold(_ version: String, install: @escaping () -> Void) {
        self.version = version
        installer = install
        onChange?(version)
    }

    /// La instalación que esperaba se cayó: ya no hay nada listo y se puede volver a buscar.
    public func drop() {
        guard version != nil else { return }
        version = nil
        installer = nil
        onChange?(nil)
    }

    public func install() { installer?() }
}

/// Un reinicio para actualizar que ya se pidió.
public enum UpdateRestart: Equatable, Sendable {
    /// Lo pediste viendo qué se corta: no se pregunta otra vez.
    case now
    /// Salió solo, en un momento de calma: si justo arrancó algo, se sigue esperando.
    case whenCalm
}

/// Las actualizaciones de la app, para el menú y los ajustes. Sin un `AppUpdating` conectado (al
/// correr con `swift run` o en los tests) no hay nada que mostrar.
@MainActor
@Observable
public final class AppUpdates {
    public static let shared = AppUpdates()

    /// Cuánta calma hace falta para reiniciar solo: mirando Havebee, más, porque podés estar leyendo o pensando.
    static let calmBehind: TimeInterval = 10
    static let calmInFront: TimeInterval = 120
    /// Un reinicio que no llegó a cerrar la app en este tiempo no cuenta: la próxima salida pregunta como siempre.
    static let restartWindow: TimeInterval = 60

    @ObservationIgnored private var updater: AppUpdating?
    /// La versión bajada que espera a que se cierre la app.
    public private(set) var readyVersion: String?
    /// Elegiste «Cuando nadie esté trabajando».
    public private(set) var waitsForCalm = false
    /// La última vez que tocaste algo con Havebee al frente: no se reinicia abajo de tus manos.
    @ObservationIgnored private var lastTouch: Date?
    @ObservationIgnored private var isBusy: @MainActor () -> Bool = { false }
    @ObservationIgnored private var calm = CalmWatch()
    @ObservationIgnored private var calmTimer: Timer?
    @ObservationIgnored private var requested: (restart: UpdateRestart, at: Date)?
    public private(set) var canCheck = false
    /// Copias para que la vista se redibuje al cambiarlas; el valor de verdad lo guarda el updater.
    public private(set) var automaticChecks = false
    public private(set) var automaticDownloads = false

    public init() {}

    public var isAvailable: Bool { updater != nil }

    public func connect(_ updater: AppUpdating) {
        self.updater = updater
        automaticChecks = updater.automaticallyChecksForUpdates
        automaticDownloads = updater.automaticallyDownloadsUpdates
        canCheck = updater.canCheckForUpdates
        updater.observeCanCheck { [weak self] in self?.canCheck = $0 }
        updater.observeReady { [weak self] version in
            self?.readyVersion = version
            guard version == nil else { return }
            self?.requested = nil
            self?.stopWaiting()
        }
    }

    // MARK: - Versión lista

    /// Desde el menú o los ajustes, donde no se ve qué se corta: si hay algo, pregunta. Va antes de avisarle
    /// al instalador porque una salida cancelada después dejaría al próximo ⌘Q reabriendo la app.
    func installAndRelaunch(_ summary: RestartSummary,
                            confirm: @MainActor (_ version: String, _ cost: String) -> Bool = AppUpdates.confirmRestart) {
        guard let readyVersion else { return }
        let cost = summary.lines
        guard !cost.contains(where: { $0.kind != .continues }) || confirm(readyVersion, cost.map(\.text).joined(separator: "\n")) else { return }
        restartNow()
    }

    private static func confirmRestart(version: String, cost: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "¿Instalar Havebee \(version) y reiniciar?")
        alert.informativeText = cost
        alert.addButton(withTitle: String(localized: "Instalar y reiniciar"))
        alert.addButton(withTitle: String(localized: "Cancelar"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// «Reiniciar ahora».
    public func restartNow(at now: Date = Date()) { restart(.now, at: now) }

    /// «Cuando nadie esté trabajando»: reinicia después de un rato sin nada corriendo ni a medio escribir.
    public func restartWhenCalm(isBusy: @escaping @MainActor () -> Bool) {
        guard readyVersion != nil else { return }
        self.isBusy = isBusy
        calm = CalmWatch()
        waitsForCalm = true
        calmTimer?.invalidate()
        calmTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkCalm() }
        }
    }

    /// «Al cerrar» o «Dejar de esperar»: se instala cuando cierres la app.
    public func stopWaiting() {
        waitsForCalm = false
        calmTimer?.invalidate()
        calmTimer = nil
    }

    /// `idle`: hace cuánto que no tocás el teclado ni el mouse.
    func checkCalm(now: Date = Date(), inFront: Bool = NSApp?.isActive == true, idle: TimeInterval = AppUpdates.idleTime()) {
        if inFront { lastTouch = now.addingTimeInterval(-idle) }
        guard waitsForCalm, pendingRestart(now: now) == nil,
              calm.isCalm(for: inFront ? Self.calmInFront : Self.calmBehind, busy: isBusy(), lastTouch: lastTouch, now: now) else { return }
        restart(.whenCalm, at: now)
    }

    /// Lo lleva macOS, así cuenta todo: una tecla, la rueda, mover el puntero.
    nonisolated static func idleTime() -> TimeInterval {
        CGEventType(rawValue: ~0).map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) } ?? 0
    }

    private func restart(_ restart: UpdateRestart, at now: Date) {
        guard readyVersion != nil else { return }
        requested = (restart, now)
        updater?.installAndRelaunch()
    }

    /// El reinicio que está cerrando la app, para que la salida sepa si preguntar.
    func pendingRestart(now: Date = Date()) -> UpdateRestart? {
        guard let requested, now.timeIntervalSince(requested.at) < Self.restartWindow else { return nil }
        return requested.restart
    }

    /// La salida se canceló.
    func restartCancelled() {
        requested = nil
        calm = CalmWatch()
    }

    public func checkForUpdates() {
        updater?.checkForUpdates()
    }

    public func setAutomaticChecks(_ on: Bool) {
        updater?.automaticallyChecksForUpdates = on
        automaticChecks = updater?.automaticallyChecksForUpdates ?? false
    }

    public func setAutomaticDownloads(_ on: Bool) {
        updater?.automaticallyDownloadsUpdates = on
        automaticDownloads = updater?.automaticallyDownloadsUpdates ?? false
    }

    /// La versión instalada, para los ajustes: «0.2.0 (412)».
    public static func versionText(_ info: [String: Any]?) -> String? {
        guard let version = info?["CFBundleShortVersionString"] as? String else { return nil }
        guard let build = info?["CFBundleVersion"] as? String, !build.isEmpty else { return version }
        return "\(version) (\(build))"
    }
}
