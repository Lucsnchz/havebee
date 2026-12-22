import AppKit
import HiveCore
import SwiftUI

/// La app (la arranca el ejecutable `Hive`).
public struct HiveApplication: App {
    /// Identificador de la ventana principal (también es el de su NSWindow).
    static let mainWindowId = "main"

    @NSApplicationDelegateAdaptor(HiveAppDelegate.self) private var appDelegate
    @State private var store = AppStore.shared
    @AppStorage("layout") private var layout: HiveLayout = .tree
    @AppStorage(AppAppearance.key) private var appearance: AppAppearance = .system

    public init() {}

    public var body: some Scene {
        Window("Havebee", id: Self.mainWindowId) {
            ContentView()
                .environment(store)
                .frame(minWidth: 880, minHeight: 540)
                // Con la vista compacta, barra de herramientas baja y sin título (las pestañas ya lo dicen).
                .background(WindowChrome(compact: layout == .compact))
                .preferredColorScheme(appearance.colorScheme)
                .onChange(of: appearance, initial: true) { NSApp.appearance = appearance.native }
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            HiveCommands(store: store)
        }

        Settings {
            SettingsView(dataFolder: store.environment.paths.root, agents: store.environment.agents, account: store.account,
                         canKeepRunning: store.environment.guardian != nil)
                .preferredColorScheme(appearance.colorScheme)
                .onChange(of: appearance, initial: true) { NSApp.appearance = appearance.native }
        }
    }
}

final class HiveAppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?
    private var mouseMonitor: Any?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Hive tiene una sola ventana: sin pestañas de ventana (y sin «Nueva pestaña» en ⌘T).
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.appearance = AppAppearance.read().native
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Necesario cuando se corre el binario suelto (swift run) en lugar del .app.
        NSApp.setActivationPolicy(.regular)
        // Si se reinició sola para actualizarse mientras usabas otra app, el teclado queda ahí.
        if let app = QuietRelaunch.takeApp() {
            NSApp.yieldActivation(to: app)
            app.activate(from: .current)
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        MainActor.assumeIsolated {
            let store = AppStore.shared
            store.start()
            UsageStats.shared.connectIfReal()
            UsageStats.shared.used()
            if let notifier = store.environment.notifier as? SystemNotifier {
                notifier.onReply = { [weak store] id, text in
                    guard let store else { return }
                    ReplySender.send(text, sessionId: id, store: store)
                }
            }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                let handled = MainActor.assumeIsolated {
                    // Con Havebee siempre al frente no hay otro momento del día en que avise.
                    UsageStats.shared.used()
                    return HiveCommands.handleKeyDown(event)
                }
                return handled ? nil : event
            }
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { event in
                let handled = MainActor.assumeIsolated { HiveNavigator.handleOtherMouse(event, store: store) }
                return handled ? nil : event
            }
        }
    }

    /// Cerrar la ventana no corta las sesiones: siguen corriendo y avisando.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidBecomeActive(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppStore.shared.appBecameActive()
            UsageStats.shared.used()
            // Quizás instalaste un agente en la terminal: que el menú «Sesión» no lo siga dando por faltante.
            AgentAvailability.shared(for: AppStore.shared).refreshIfStale()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppRelaunch.openAgainIfRequested() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let restart = AppUpdates.shared.pendingRestart()
            let reply = Self.terminateReply(store: AppStore.shared, restart: restart, reopens: AppRelaunch.isRequested,
                                            isLoggingOut: Self.isLoggingOut, leave: Self.askToLeave) { message, summary in
                let alert = NSAlert()
                alert.messageText = message
                alert.informativeText = QuitWarning.detail(summary)
                alert.addButton(withTitle: String(localized: "Salir"))
                alert.addButton(withTitle: String(localized: "Cancelar"))
                return alert.runModal() == .alertFirstButtonReturn
            }
            if reply == .terminateCancel {
                AppUpdates.shared.restartCancelled()
                AppRelaunch.cancel()
            } else if restart == .whenCalm, !NSApp.isActive {
                QuietRelaunch.remember(NSWorkspace.shared.frontmostApplication)
            }
            return reply
        }
    }

    /// Si hay sesiones trabajando, comandos corriendo o algo escrito sin mandar, pregunta con `confirm` antes de salir.
    /// Si cancelás, no se corta nada. `restart`: el reinicio para actualizar que pidió la salida, si fue uno.
    @MainActor
    static func terminateReply(store: AppStore, restart: UpdateRestart? = nil, confirm: (String) -> Bool) -> NSApplication.TerminateReply {
        terminateReply(store: store, restart: restart, reopens: false, isLoggingOut: false, leave: { _, _ in nil }) { message, _ in confirm(message) }
    }

    /// `reopens`: se cierra para volver a abrirse. `leave`: qué hacer con lo que puede seguir sin Havebee; nil cancela.
    @MainActor
    static func terminateReply(store: AppStore, restart: UpdateRestart?, reopens: Bool, isLoggingOut: Bool,
                               leave: (_ message: String, _ summary: RestartSummary) -> QuitChoice?,
                               confirm: (_ message: String, _ summary: RestartSummary) -> Bool) -> NSApplication.TerminateReply {
        /// Pregunta por lo que se pierde, si se pierde algo.
        func accepts(_ leaving: AppStore.Leaving) -> Bool {
            store.quitMessage(leaving: leaving).map { confirm($0, store.restartSummary(leaving: leaving)) } ?? true
        }
        var leaving = AppStore.Leaving.nothing
        if restart != nil || reopens {
            leaving = store.leavingOnRestart
            if restart == .whenCalm, store.isBusyForRestart { return .terminateCancel }
            if restart == nil, !accepts(leaving) { return .terminateCancel }
        } else if case let summary = store.restartSummary(leaving: .busy), !summary.continuing.isEmpty, store.leavingOnRestart != .nothing, !isLoggingOut {
            // Al salir de tu sesión de macOS se corta igual: ahí no hay nada que elegir.
            switch store.environment.quitChoice() {
            case .leave:
                guard accepts(.busy) else { return .terminateCancel }
                leaving = .busy
            case .cut:
                // Que corte lo que trabaja ya lo elegiste; perder algo que escribiste, no.
                guard store.restartSummary(leaving: .nothing).unsent.isEmpty || accepts(.nothing) else { return .terminateCancel }
            case nil:
                let message = store.quitMessage(leaving: .nothing) ?? QuitWarning.message(working: summary.continuing.count, commands: 0) ?? ""
                var summary = summary
                summary.unsentIfCut = store.restartSummary(leaving: .nothing).unsent.filter { !summary.unsent.contains($0) }
                guard let choice = leave(message, summary) else { return .terminateCancel }
                if choice == .leave { leaving = .busy }
            }
        } else if !accepts(.nothing) {
            return .terminateCancel
        }
        store.shutdown(leaving: leaving)
        return .terminateNow
    }

    /// «Dejarlos trabajando» o «Cortar todo». nil: no salir.
    @MainActor
    private static func askToLeave(_ message: String, _ summary: RestartSummary) -> QuitChoice? {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = QuitWarning.leavingDetail(summary)
        alert.addButton(withTitle: String(localized: "Dejarlos trabajando"))
        alert.addButton(withTitle: String(localized: "Cortar todo"))
        alert.addButton(withTitle: String(localized: "Cancelar"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Hacer siempre esto")
        let choice: QuitChoice
        switch alert.runModal() {
        case .alertFirstButtonReturn: choice = .leave
        case .alertSecondButtonReturn: choice = .cut
        default: return nil
        }
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(choice.rawValue, forKey: AppSettings.quitChoiceKey) }
        return choice
    }

    /// macOS está cerrando tu sesión (o la Mac): lo dice en el pedido de salir.
    @MainActor
    private static var isLoggingOut: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == AEEventID(kAEQuitApplication) else { return false }
        return QuitChoice.isLoggingOut(event)
    }
}

/// Qué hace ⌘Q con lo que puede seguir sin Havebee.
enum QuitChoice: String, Equatable, Sendable {
    case leave, cut

    static func read(_ defaults: UserDefaults = .standard) -> QuitChoice? {
        defaults.string(forKey: AppSettings.quitChoiceKey).flatMap(QuitChoice.init)
    }

    static func isLoggingOut(_ event: NSAppleEventDescriptor) -> Bool {
        let why = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) ?? event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        guard let why else { return false }
        let reasons = [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart, kAEShowShutdownDialog, kAEShutDown].map { OSType($0) }
        return reasons.contains(why.enumCodeValue) || reasons.contains(why.typeCodeValue)
    }
}

/// Ajusta la ventana según la vista: en la compacta, barra de herramientas baja y sin título.
/// La escena no puede cambiar `.windowToolbarStyle` según un ajuste, así que se hace en AppKit.
private struct WindowChrome: NSViewRepresentable {
    let compact: Bool

    func makeNSView(context: Context) -> WindowChromeView { WindowChromeView() }

    func updateNSView(_ view: WindowChromeView, context: Context) {
        view.compact = compact
    }
}

private final class WindowChromeView: NSView {
    var compact = false {
        didSet { if compact != oldValue { apply() } }
    }
    private var observation: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // SwiftUI vuelve a mostrar el título cada vez que cambia: lo ocultamos de nuevo.
        observation = window?.observe(\.titleVisibility) { [weak self] window, _ in
            MainActor.assumeIsolated { self?.hideTitleIfCompact(window) }
        }
        apply()
    }

    private func apply() {
        guard let window else { return }
        window.toolbarStyle = compact ? .unifiedCompact : .unified
        window.titleVisibility = compact ? .hidden : .visible
    }

    private func hideTitleIfCompact(_ window: NSWindow) {
        if compact && window.titleVisibility != .hidden { window.titleVisibility = .hidden }
    }
}

/// Cerrar Havebee y volver a abrirla (para cambiar de idioma). Pregunta como cualquier salida.
@MainActor
enum AppRelaunch {
    private(set) static var isRequested = false

    static func request() {
        isRequested = true
        NSApp.terminate(nil)
    }

    static func cancel() { isRequested = false }

    /// Espera a que este proceso termine: dos Havebee a la vez se pisarían los datos.
    static func command(pid: pid_t, bundle: URL) -> [String] {
        ["-c", "while /bin/kill -0 \"$0\" 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open \"$1\"", String(pid), bundle.path]
    }

    /// Al salir, cuando ya no se puede cancelar.
    static func openAgainIfRequested(_ bundle: URL = Bundle.main.bundleURL) {
        guard isRequested, bundle.pathExtension == "app" else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = command(pid: ProcessInfo.processInfo.processIdentifier, bundle: bundle)
        try? process.run()
    }
}

/// Qué app estabas usando cuando Havebee se reinició sola: al volver no te saca el teclado.
enum QuietRelaunch {
    private static let key = "quietRelaunch"
    /// Más viejo que esto, la app se abrió por otra cosa.
    static let window: TimeInterval = 300

    static func remember(_ app: NSRunningApplication?, now: Date = Date(), defaults: UserDefaults = .standard) {
        guard let app else { return }
        defaults.set(["pid": Double(app.processIdentifier), "at": now.timeIntervalSince1970], forKey: key)
    }

    /// Se usa una sola vez.
    static func takeApp(now: Date = Date(), defaults: UserDefaults = .standard) -> NSRunningApplication? {
        guard let saved = defaults.dictionary(forKey: key) as? [String: Double] else { return nil }
        defaults.removeObject(forKey: key)
        guard let pid = saved["pid"], let at = saved["at"], now.timeIntervalSince1970 - at < window else { return nil }
        return NSRunningApplication(processIdentifier: pid_t(pid))
    }
}

/// Aviso al salir si hay cosas corriendo (sesiones trabajando, esperando permiso o en pausa, procesos en
/// terminales, comandos) o algo escrito que se perdería.
enum QuitWarning {
    static func message(working: Int, commands: Int, permission: Int = 0, paused: Int = 0, processes: Int = 0,
                        texts: Int = 0, comments: Int = 0) -> String? {
        var parts: [String] = []
        if working > 0 { parts.append(working == 1 ? String(localized: "una sesión trabajando") : String(localized: "\(working) sesiones trabajando")) }
        if permission > 0 {
            parts.append(permission == 1 ? String(localized: "una sesión esperando tu permiso") : String(localized: "\(permission) sesiones esperando tu permiso"))
        }
        if paused > 0 {
            parts.append(paused == 1 ? String(localized: "una sesión en pausa por el límite de uso") : String(localized: "\(paused) sesiones en pausa por el límite de uso"))
        }
        if processes > 0 {
            parts.append(processes == 1 ? String(localized: "un proceso corriendo en una terminal") : String(localized: "\(processes) procesos corriendo en terminales"))
        }
        if commands > 0 { parts.append(commands == 1 ? String(localized: "un comando corriendo") : String(localized: "\(commands) comandos corriendo")) }
        if texts > 0 { parts.append(texts == 1 ? String(localized: "un texto sin mandar") : String(localized: "\(texts) textos sin mandar")) }
        if comments > 0 { parts.append(comments == 1 ? String(localized: "un comentario de un diff sin mandar") : String(localized: "\(comments) comentarios de un diff sin mandar")) }
        return parts.isEmpty ? nil : String(localized: "Hay \(NameList.text(parts, limit: parts.count, quoted: false))")
    }

    /// Qué pasa si lo dejás trabajando, y qué se corta o se pierde igual.
    static func leavingDetail(_ summary: RestartSummary) -> String {
        ([String(localized: "Si los dejás, siguen sin Havebee: quedan a la vista en la barra de menú y siguen gastando tu límite de uso.")]
            + summary.lines.filter { $0.kind != .continues }.map(\.text) + [summary.cutWarning].compactMap { $0 }).joined(separator: "\n\n")
    }

    /// Qué pasa si salís igual: lo que se corta y vuelve, y dónde está lo escrito que se pierde.
    static func detail(_ summary: RestartSummary) -> String {
        let lost = RestartSummary(unsent: summary.unsent).lines.map(\.text)
        guard !summary.isEmpty else { return lost.joined() }
        return ([lost.isEmpty ? String(localized: "Si salís se cortan.") : String(localized: "Si salís, lo que está corriendo se corta.")] + lost
            + [String(localized: "Al volver a abrir cada conversación, Havebee retoma automáticamente el trabajo que quedó pendiente en Claude, Codex o Grok. Si ya terminó o espera tu respuesta, no envía nada.")])
            .joined(separator: " ")
    }
}

extension Color {
    /// El acento de Hive (miel en oscuro, ámbar en claro). Es `Theme.accent`: cambia solo con la apariencia.
    static var honey: Color { Theme.accent }
}

extension SessionKind {
    var color: Color {
        switch self {
        case .claude: Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: Color(red: 0.45, green: 0.66, blue: 0.96)
        case .gemini: Color(red: 0.45, green: 0.50, blue: 0.98)
        case .grok: .primary
        case .shell: .secondary
        }
    }
}
