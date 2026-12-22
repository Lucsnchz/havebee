import AppKit
import HiveCore
import SwiftUI
import UserNotifications

/// Ajustes del usuario (en UserDefaults).
public struct AppSettings: Equatable, Sendable {
    /// Claude, Codex y Grok en la terminal normal: la charla queda en el scroll, también después de /clear.
    public var claudeInline: Bool
    /// Decirles a Claude, Codex y Grok dónde está el historial completo de la sesión.
    public var historyHint: Bool
    /// Claude muestra en su barra de estado cuánto contexto y cuánto de tus límites usaste.
    public var showClaudeUsage: Bool
    /// Avisar cuando termina algo largo en una Terminal que no estás mirando.
    public var notifiesLongCommands: Bool
    /// Contestar permisos de Claude desde el Inicio (apagado por defecto).
    public var answersPermissions: Bool
    /// Las terminales siguen cuando Havebee se cierra o se actualiza (apagado por defecto).
    public var keepsAgentsRunning: Bool

    public init(claudeInline: Bool = true, historyHint: Bool = true, showClaudeUsage: Bool = true, notifiesLongCommands: Bool = true,
                answersPermissions: Bool = false, keepsAgentsRunning: Bool = false) {
        self.claudeInline = claudeInline
        self.historyHint = historyHint
        self.showClaudeUsage = showClaudeUsage
        self.notifiesLongCommands = notifiesLongCommands
        self.answersPermissions = answersPermissions
        self.keepsAgentsRunning = keepsAgentsRunning
    }

    static let claudeInlineKey = "claudeInlineTerminal"
    static let historyHintKey = "historyHintForAgents"
    /// Sonido en los avisos del sistema (Bool, true por defecto).
    static let notificationSoundKey = "notificationSound"
    /// Aviso de lo que termina en una Terminal (Bool, true por defecto).
    static let longCommandsKey = "notifyLongCommands"
    /// Contestar permisos de Claude desde el Inicio (Bool, false por defecto). No viaja con la cuenta.
    static let answersPermissionsKey = "answersPermissionsFromHome"
    /// Que las terminales sigan sin Havebee (Bool, false por defecto). No viaja con la cuenta.
    static let keepsAgentsRunningKey = "keepsAgentsRunning"
    /// Qué hace ⌘Q con algo trabajando que puede seguir (`QuitChoice`). No viaja con la cuenta.
    static let quitChoiceKey = "quitWhileWorking"
    /// Uso de Claude en su barra de estado (Bool, true por defecto).
    static let showClaudeUsageKey = "showClaudeUsage"
    /// «Qué se guarda» en la cuenta, en esta computadora (no viajan: cada una elige).
    static let saveProjectsKey = "accountSaveProjects"
    static let saveHistoryKey = "accountSaveHistory"
    static let saveConversationsKey = "accountSaveConversations"

    public static func read(_ defaults: UserDefaults = .standard) -> AppSettings {
        AppSettings(claudeInline: defaults.object(forKey: claudeInlineKey) as? Bool ?? true,
                    historyHint: defaults.object(forKey: historyHintKey) as? Bool ?? true,
                    showClaudeUsage: defaults.object(forKey: showClaudeUsageKey) as? Bool ?? true,
                    notifiesLongCommands: defaults.object(forKey: longCommandsKey) as? Bool ?? true,
                    answersPermissions: defaults.object(forKey: answersPermissionsKey) as? Bool ?? false,
                    keepsAgentsRunning: defaults.object(forKey: keepsAgentsRunningKey) as? Bool ?? false)
    }
}

public struct SettingsView: View {
    private let dataFolder: URL
    private let agents: AgentStorage?
    private let account: AccountModel?
    private let canKeepRunning: Bool

    /// - Parameter agents: dónde guardan su configuración los agentes, para revisarla (por ejemplo, el
    ///   notify de Codex). Sin él no se revisa nada.
    /// - Parameter account: la cuenta de Havebee. La pestaña aparece solo si su servidor está disponible.
    /// - Parameter canKeepRunning: si esta app trae al guardián, que cuida las terminales cuando se cierra.
    public init(dataFolder: URL, agents: AgentStorage? = nil, account: AccountModel? = nil, canKeepRunning: Bool = false) {
        self.dataFolder = dataFolder
        self.agents = agents
        self.account = account
        self.canKeepRunning = canKeepRunning
    }

    @AppStorage(SettingsTab.key) private var tab: SettingsTab = .general

    public var body: some View {
        TabView(selection: $tab) {
            SettingsGeneralPane(agents: agents, canKeepRunning: canKeepRunning)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            SettingsTerminalPane()
                .tabItem { Label("Terminal", systemImage: "terminal") }
                .tag(SettingsTab.terminal)
            SettingsNotificationsPane()
                .tabItem { Label("Avisos", systemImage: "bell.badge") }
                .tag(SettingsTab.notifications)
            SettingsPrivacyPane(dataFolder: dataFolder)
                .tabItem { Label("Privacidad", systemImage: "hand.raised") }
                .tag(SettingsTab.privacy)
            if let account, account.environment.isAvailable {
                SettingsAccountPane(account: account)
                    .tabItem { Label("Cuenta", systemImage: "person.crop.circle") }
                    .tag(SettingsTab.account)
            }
        }
        .frame(width: 540)
    }
}

/// La pestaña de Ajustes que está a la vista (un aviso puede pedir abrir Cuenta).
enum SettingsTab: String {
    case general, terminal, notifications, privacy, account
    static let key = "settingsTab"
}

/// Apariencia, historial, agentes y actualizaciones.
struct SettingsGeneralPane: View {
    @AppStorage(AppAppearance.key) private var appearance: AppAppearance = .system
    @AppStorage(AppSettings.claudeInlineKey) private var claudeInline = true
    @AppStorage(AppSettings.historyHintKey) private var historyHint = true
    @AppStorage(AppSettings.showClaudeUsageKey) private var showClaudeUsage = true
    @AppStorage(AppSettings.keepsAgentsRunningKey) private var keepsAgentsRunning = false
    @AppStorage(AppSettings.quitChoiceKey) private var quitChoice = ""
    private let updates = AppUpdates.shared
    var agents: AgentStorage?
    /// Si esta app trae al guardián (con `swift run`, no).
    var canKeepRunning = false
    /// El aviso de que el notify de Codex no se pudo leer (nil si está bien o no hay).
    @State private var codexNotifyWarning: String?
    static let historyHintText = String(localized: "Claude, Codex y Grok saben dónde está el historial completo de la sesión (incluido lo anterior a cada /clear) y lo leen solo si hace falta.")

    var body: some View {
        Form {
            Section {
                Picker("Aplicación", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Apariencia")
            } footer: {
                SettingsFooter(String(localized: "Cambia toda la app al instante. En Terminal podés elegir otro tema o seguir el de la aplicación."))
            }
            SettingsLanguageSection()
            Section {
                Toggle(isOn: $claudeInline) {
                    Text("Claude, Codex y Grok en la terminal normal")
                    Text("La charla queda en el scroll de la terminal, también después de /clear, para leerla y copiarla. Si lo desactivás, usan su pantalla completa con su propio scroll.")
                }
                Toggle(isOn: $historyHint) {
                    Text("Avisarle a la IA que existe el historial")
                    Text(Self.historyHintText)
                }
            } header: {
                Text("Historial")
            } footer: {
                SettingsFooter(String(localized: "Los cambios se aplican al abrir o reiniciar cada sesión."))
            }
            Section("Agentes") {
                if canKeepRunning {
                    Toggle(isOn: $keepsAgentsRunning) {
                        Text("Que sigan trabajando sin Havebee")
                        Text("Al actualizarla o cerrarla, los agentes, las terminales y los comandos no se cortan. Vale para lo que abras o reinicies desde ahora. Si apagás la Mac, se cortan igual.")
                    }
                    if keepsAgentsRunning {
                        Picker("Al cerrar con algo trabajando", selection: $quitChoice) {
                            Text("Preguntar").tag("")
                            Text("Dejarlo trabajando").tag(QuitChoice.leave.rawValue)
                            Text("Cortar todo").tag(QuitChoice.cut.rawValue)
                        }
                    }
                }
                Toggle(isOn: $showClaudeUsage) {
                    Text("Mostrar uso de Claude en su barra")
                    Text("La barra de estado de Claude muestra cuánto usaste de tu límite. Si lo apagás, tampoco se ven el modelo, el contexto y los límites de Claude en Havebee, ni avisa al llegar al 90 %. Se aplica al abrir o reiniciar la sesión.")
                }
                if let codexNotifyWarning {
                    Label {
                        Text("No entiendo el formato de tu notify de Codex: Havebee no lo va a ejecutar")
                        Text(codexNotifyWarning)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            if updates.isAvailable {
                Section {
                    if let version = updates.readyVersion {
                        LabeledContent {
                            Button("Instalar y reiniciar") { updates.installAndRelaunch(AppStore.shared.restartSummary()) }
                                .help("Cierra Havebee, instala la versión nueva y la vuelve a abrir")
                        } label: {
                            Text("Versión \(version) lista")
                            Text("Si no hacés nada, se instala cuando cierres Havebee.")
                        }
                    }
                    Toggle(isOn: Binding(get: { updates.automaticChecks }, set: { updates.setAutomaticChecks($0) })) {
                        Text("Buscar actualizaciones automáticamente")
                        Text("Una vez por día. También desde el menú Havebee → «Buscar actualizaciones…».")
                    }
                    Toggle(isOn: Binding(get: { updates.automaticDownloads }, set: { updates.setAutomaticDownloads($0) })) {
                        Text("Descargarlas e instalarlas solas")
                        Text("Se instalan al cerrar Havebee, sin cortar lo que esté corriendo.")
                    }
                    .disabled(!updates.automaticChecks)
                } header: {
                    Text("Actualizaciones")
                } footer: {
                    if let version = AppUpdates.versionText(Bundle.main.infoDictionary) {
                        SettingsFooter(String(localized: "Versión instalada: \(version)."))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .task { await refreshCodexNotify() }
        // Al volver (por ejemplo, después de arreglar el config.toml).
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshCodexNotify() }
        }
    }

    /// Lee el config.toml de Codex fuera del hilo principal.
    private func refreshCodexNotify() async {
        guard let agents else { return }
        codexNotifyWarning = await Task.detached(priority: .utility) { Self.codexNotifyWarning(agents) }.value
    }

    /// Si Codex tiene un `notify` que no se entiende, Hive no lo puede seguir llamando: dónde mirar.
    nonisolated static func codexNotifyWarning(_ agents: AgentStorage) -> String? {
        guard agents.codexNotifyStatus().unreadable else { return nil }
        let file = agents.codexHome.appendingPathComponent("config.toml").path.tildePath
        return String(localized: "Revisá la línea notify de \(file): tiene que ser una lista, como notify = [\"programa\", \"argumento\"].")
    }
}

/// El idioma, que macOS elige al abrir la app: por eso pide reiniciar.
struct SettingsLanguageSection: View {
    var defaults: UserDefaults = .standard
    var domain = Bundle.main.bundleIdentifier ?? ""
    @State private var chosen = AppLanguage.system
    /// El que estaba al abrir Ajustes: con otro elegido hace falta reiniciar.
    @State private var initial = AppLanguage.system

    var body: some View {
        Section {
            Picker("Idioma", selection: Binding(get: { chosen }, set: { choose($0) })) {
                Text("Como la Mac").tag(AppLanguage.system)
                // Cada uno en su idioma: así lo encontrás aunque no entiendas el otro.
                Text(verbatim: "Español").tag(AppLanguage.spanish)
                Text(verbatim: "English").tag(AppLanguage.english)
            }
            if chosen != initial {
                LabeledContent {
                    Button("Reiniciar Havebee") { AppRelaunch.request() }
                } label: {
                    Text("Se aplica al reiniciar")
                    Text("Si hay algo trabajando, pregunta antes de cortarlo.")
                }
            }
        }
        .onAppear {
            chosen = AppLanguage.chosen(defaults, domain: domain)
            initial = chosen
        }
    }

    private func choose(_ language: AppLanguage) {
        language.choose(defaults)
        chosen = language
    }
}

/// Letra, cursor, tema, tecla Option y rueda del mouse de la terminal, y el editor para abrir archivos.
struct SettingsTerminalPane: View {
    @AppStorage(TerminalPreferences.fontNameKey) private var fontName = TerminalPreferences.systemFontName
    @AppStorage(TerminalPreferences.fontSizeKey) private var fontSize = TerminalPreferences.defaultFontSize
    @AppStorage(TerminalPreferences.cursorKey) private var cursor = TerminalPreferences.Cursor.blinkBlock.rawValue
    @AppStorage(TerminalPreferences.themeKey) private var theme = TerminalPreferences.Theme.system.rawValue
    @AppStorage(TerminalPreferences.optionKeyKey) private var optionKey = TerminalPreferences.OptionKey.characters.rawValue
    @AppStorage(TerminalPreferences.wheelSpeedKey) private var wheelSpeed = TerminalPreferences.defaultWheelSpeed
    @AppStorage(ExternalApps.preferredEditorKey) private var preferredEditor = ""
    @State private var families: [String] = []
    @State private var editors: [ExternalApp] = []

    var body: some View {
        Form {
            Section {
                Picker("Fuente", selection: $fontName) {
                    ForEach(families.isEmpty ? [fontName] : families, id: \.self) { family in
                        Text(family).tag(family)
                    }
                }
                LabeledContent("Tamaño") {
                    HStack(spacing: 8) {
                        Text("\(Int(fontSize)) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Stepper("Tamaño", value: $fontSize, in: TerminalPreferences.fontSizeRange, step: 1)
                            .labelsHidden()
                    }
                }
                Picker("Cursor", selection: cursorShape) {
                    ForEach(TerminalPreferences.CursorShape.allCases) { shape in
                        Text(shape.label).tag(shape)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("Que parpadee", isOn: cursorBlinks)
                Picker("Tema de la terminal", selection: $theme) {
                    ForEach(TerminalPreferences.Theme.allCases) { theme in
                        Text(theme.label).tag(theme.rawValue)
                    }
                }
                Picker(selection: $optionKey) {
                    ForEach(TerminalPreferences.OptionKey.allCases) { option in
                        Text(option.label).tag(option.rawValue)
                    }
                } label: {
                    Text("Tecla ⌥ Option")
                    Text("Desactivá Meta para escribir tildes, @ y corchetes. ⌥← y ⌥→ siguen saltando de a palabras.")
                }
                LabeledContent {
                    HStack(spacing: 8) {
                        Text(wheelSpeed == 1 ? "1 renglón por paso" : "\(wheelSpeed) renglones por paso")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Stepper("Velocidad de la rueda", value: $wheelSpeed, in: TerminalPreferences.wheelSpeedRange)
                            .labelsHidden()
                    }
                } label: {
                    Text("Velocidad de la rueda")
                    Text("Solo para la rueda del mouse: el trackpad y los programas que usan el mouse no cambian.")
                }
            } header: {
                Text("Terminal")
            } footer: {
                SettingsFooter(String(localized: "Se aplica al instante en todas las terminales abiertas."))
            }
            Section("Editor") {
                Picker(selection: $preferredEditor) {
                    Text("El primero instalado").tag("")
                    ForEach(editors) { app in
                        Label { Text(app.name) } icon: { Image(nsImage: ExternalApps.icon(app)) }.tag(app.id)
                    }
                } label: {
                    Text("Abrir archivos con")
                    Text("Para ⌘clic en la terminal y «Abrir en el editor». Los proyectos de Android se abren en Android Studio y los de Xcode en Xcode.")
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            editors = ExternalApps.editors
            families = await Task.detached(priority: .userInitiated) { TerminalPreferences.monospacedFamilies() }.value
            if !families.contains(fontName) { families.append(fontName) }
        }
    }

    private var currentCursor: TerminalPreferences.Cursor {
        TerminalPreferences.Cursor(rawValue: cursor) ?? .blinkBlock
    }

    private var cursorShape: Binding<TerminalPreferences.CursorShape> {
        Binding(get: { currentCursor.shape },
                set: { cursor = TerminalPreferences.Cursor(shape: $0, blinking: currentCursor.blinks).rawValue })
    }

    private var cursorBlinks: Binding<Bool> {
        Binding(get: { currentCursor.blinks },
                set: { cursor = TerminalPreferences.Cursor(shape: currentCursor.shape, blinking: $0).rawValue })
    }
}

/// Estado de los avisos del sistema y sonido.
struct SettingsNotificationsPane: View {
    @AppStorage(AppSettings.notificationSoundKey) private var notificationSound = true
    @AppStorage(AppSettings.longCommandsKey) private var longCommands = true
    @AppStorage(AppSettings.answersPermissionsKey) private var answersPermissions = false
    @State private var status: UNAuthorizationStatus?

    /// Los avisos solo existen dentro de Hive.app (con bundle). En los tests y con `swift run`,
    /// UNUserNotificationCenter no se puede usar.
    static var canAskSystem: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Avisos de macOS") {
                    HStack(spacing: 6) {
                        Image(systemName: statusSymbol)
                            .foregroundStyle(statusColor)
                        Text(statusText)
                            .foregroundStyle(.secondary)
                    }
                }
                if status == .denied {
                    Button("Abrir Ajustes del Sistema") { openSystemSettings() }
                }
                Toggle(isOn: $notificationSound) {
                    Text("Sonido en los avisos")
                    Text("Suena con cada aviso.")
                }
                Toggle(isOn: $longCommands) {
                    Text("Avisar cuando termina algo en una Terminal")
                    Text("Si tardó más de 10 segundos y no la estabas mirando, dice qué terminó y cuánto tardó.")
                }
            } header: {
                Text("Avisos")
            } footer: {
                SettingsFooter(String(localized: "Havebee avisa cuando algo que no estás mirando te espera, termina o se corta, y al acercarte al límite de uso."))
            }
            Section {
                Toggle(isOn: $answersPermissions) {
                    Text("Contestar permisos de Claude desde el Inicio")
                    Text("La tarjeta muestra el pedido entero, con «Permitir una vez» y «Rechazar». La terminal lo pregunta igual que siempre, y vale lo que contestes primero.")
                }
            } header: {
                Text("Permisos")
            } footer: {
                SettingsFooter(String(localized: "Se aplica al abrir o reiniciar cada sesión de Claude. Las preguntas y los planes se contestan en la sesión."))
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private func refresh() async {
        guard Self.canAskSystem else { return }
        status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private var statusText: String {
        guard Self.canAskSystem else { return String(localized: "Solo desde Havebee.app") }
        switch status {
        case .authorized, .provisional, .ephemeral: return String(localized: "Activados")
        case .denied: return String(localized: "Desactivados")
        case .notDetermined: return String(localized: "Todavía no los permitiste")
        case nil: return String(localized: "Consultando…")
        @unknown default: return String(localized: "Desconocido")
        }
    }

    private var statusSymbol: String {
        switch status {
        case .authorized, .provisional, .ephemeral: "checkmark.circle.fill"
        case .denied: "xmark.octagon.fill"
        default: "questionmark.circle"
        }
    }

    private var statusColor: Color {
        switch status {
        case .authorized, .provisional, .ephemeral: Theme.info
        case .denied: Theme.danger
        default: .secondary
        }
    }

    private func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Qué manda Havebee y dónde están tus cosas.
struct SettingsPrivacyPane: View {
    let dataFolder: URL
    var stats: UsageStats = .shared

    var body: some View {
        Form {
            if stats.isAvailable {
                Section("Estadísticas") {
                    Toggle(isOn: Binding(get: { stats.isEnabled }, set: { stats.setEnabled($0) })) {
                        Text("Enviar estadísticas anónimas de uso")
                        Text("\(UsageStatsNotice.detail) Si lo apagás, no se manda nada más y se borra ese número.")
                    }
                }
            }
            Section("Tus datos") {
                LabeledContent {
                    Button("Mostrar en Finder") { NSWorkspace.shared.open(dataFolder) }
                        .help("Abre la carpeta donde Havebee guarda sus datos")
                } label: {
                    Text("Proyectos, sesiones e historial")
                    Text("Havebee los guarda en una carpeta de esta Mac.")
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Nota al pie de una sección de Ajustes.
struct SettingsFooter: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(HiveFont.meta)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
