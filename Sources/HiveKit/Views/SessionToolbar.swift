import AppKit
import HiveCore
import SwiftUI
import UniformTypeIdentifiers

/// La barra de arriba de una sesión, en tres grupos: con quién hablás, qué mirás y qué hacés. Todo con su nombre y una
/// sola vez: el proyecto ya está en el riel o en el título, y en la vista compacta la pestaña ya dice el estado y tiene
/// el **+**. Lo que no entra pasa a «Acciones».
struct SessionToolbar: ToolbarContent {
    let project: Project
    let branch: Branch
    let session: Session
    let runtime: SessionRuntime
    let active: Bool
    /// «Abrir sitio» y el remoto, si ya se sabe que van.
    let site: String?
    let remote: RemoteInfo?
    let usage: UsageMonitor
    /// De qué lado está, con otra sesión al lado.
    let side: SessionPair.Side?
    let isTree: Bool
    /// El ancho que tiene la barra (`BarMetrics.room`).
    let room: CGFloat
    let store: AppStore
    @Binding var sidePanel: String

    var body: some ToolbarContent {
        let widths = self.widths, fixed = self.fixed
        let shown = SessionBar.shown(widths, room: room - fixed, keeping: isRemoteBusy ? [.remote] : [])
        ToolbarGap(placement: .navigation)
        if session.kind.reportsConversation {
            ToolbarItem(placement: .navigation) {
                SessionAgentMenu(session: session, runtime: runtime, active: active)
            }
        } else {
            ToolbarItem(placement: .navigation) {
                Label { Text(session.kind.defaultName) } icon: { AgentLogo(kind: session.kind, size: 16) }
                    .labelStyle(.bar)
            }
            .withoutCapsule()
        }
        if shown.contains(.context) {
            ToolbarItem(placement: .navigation) { UsageBadge(sessionId: session.id, monitor: usage) }
                .withoutCapsule()
        }
        if shown.contains(.status) {
            // Al lado del título.
            ToolbarItem {
                StatusPill(status: plainStatus, unseen: runtime.unseen, kind: session.kind, background: runtime.backgroundAgents > 0)
            }
            .withoutCapsule()
        }
        // En el árbol lo dice el título de la ventana.
        if !isTree, let side {
            // Lo que sobra es del nombre.
            let spare = room - fixed - shown.reduce(0) { $0 + (widths[$1] ?? 0) }
            ToolbarItem(placement: .navigation) { PaneName(side: side, title: title).frame(width: min(nameWidth, shortName + max(0, spare))) }
                .withoutCapsule()
        }
        ToolbarFlexibleSpace()
        if shown.contains(.history) || shown.contains(.changes) {
            ToolbarItemGroup {
                SessionPanelToggles(sidePanel: $sidePanel, shown: shown)
            }
            ToolbarGap()
        }
        ToolbarItemGroup {
            if shown.contains(.newSession) {
                NewSessionMenu(branchId: branch.id, kind: session.kind)
            }
            if shown.contains(.commands) {
                SessionCommandsMenu(project: project, branch: branch)
            }
            if shown.contains(.site), let site {
                OpenSiteButton(project: project, branch: branch, url: site).labelStyle(.bar)
            }
            if shown.contains(.remote), let remote {
                RemoteActionsMenu(project: project, branch: branch, info: remote).labelStyle(.bar)
            }
            SessionMoreMenu(project: project, branch: branch, session: session, runtime: runtime, site: site, remote: remote,
                            status: status, context: context, folded: Set(widths.keys).subtracting(shown), sidePanel: $sidePanel)
        }
    }

    private var title: String { SessionTitle.shown(session, running: runtime.runningCommand) }
    /// Cuánto contexto ocupa, en Claude y Codex (nada mientras no informen).
    private var context: Double? { usage.sessions[session.id].flatMap { $0.agent == session.kind ? $0.contextPercent : nil } }
    /// Sin el código de salida, que ya está en la barra de abajo («La sesión terminó con código 1»): acá le sacaba el lugar a
    /// los botones.
    private var plainStatus: SessionStatus {
        if case .exited = runtime.status { return .exited(nil) }
        return runtime.status
    }
    private var status: String {
        StatusIndicator(status: plainStatus, unseen: runtime.unseen, kind: session.kind, background: runtime.backgroundAgents > 0).style.text
    }
    private var isRemoteBusy: Bool { store.remoteOperations[branch.id] != nil }

    // MARK: Cuánto ocupa

    /// Lo que puede pasar a «Acciones», si esta sesión lo tiene.
    private var widths: [SessionBar.Item: CGFloat] {
        let metrics = BarMetrics(isTree: isTree)
        var widths = [SessionBar.Item.history: metrics.button(String(localized: "Historial"))]
        if context != nil { widths[.context] = 60 }
        // En la vista compacta ya están en las pestañas: el estado y el +.
        if isTree {
            widths[.status] = BarMetrics.status
            widths[.newSession] = metrics.split(String(localized: "Nueva sesión"))
        }
        guard !project.isScratch else { return widths }
        widths[.changes] = metrics.button(String(localized: "Cambios"))
        widths[.commands] = metrics.menu(String(localized: "Comandos"))
        if site != nil { widths[.site] = metrics.split(String(localized: "Abrir sitio")) }
        if let remote { widths[.remote] = metrics.menu(remote.name) + (isRemoteBusy ? 48 : 0) }
        return widths
    }

    /// Lo que está siempre.
    private var fixed: CGFloat {
        let metrics = BarMetrics(isTree: isTree)
        var width = metrics.button(String(localized: "Buscar")) + metrics.menu(session.kind.defaultName) + metrics.menu(String(localized: "Acciones")) + BarMetrics.gap * 2
        if isTree {
            width += BarMetrics.title
        } else if side != nil {
            width += shortName + 24
        }
        return width
    }

    private var nameWidth: CGFloat { BarMetrics.text(title) + 26 }
    /// Lo que se reserva para el nombre de la sesión, con otra al lado.
    private var shortName: CGFloat { min(nameWidth, 200) }
}

/// Con dos sesiones a la vista, de cuál habla la barra: el lado y el nombre, como en su pestaña.
private struct PaneName: View {
    let side: SessionPair.Side
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: side.symbol).foregroundStyle(.secondary)
            Text(title).lineLimit(1).truncationMode(.tail)
        }
        .font(HiveFont.body)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("Los botones de esta barra son de «\(title)» (\(side.paneName.lowercased()))")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(side.paneName): \(title)")
    }
}

// MARK: - Medidas

/// Cuánto ocupa cada botón de la barra, contando lo que lo separa del siguiente. Se calcula y no se mide porque lo que
/// está en «Acciones» no está dibujado. Va un poco de más: si faltara lugar, macOS escondería el último botón, que es
/// justo «Acciones».
struct BarMetrics {
    /// En el árbol la barra es más alta, y sus botones más anchos.
    let isTree: Bool

    /// Entre un grupo y el siguiente.
    static let gap: CGFloat = 40
    /// Lo que se reserva para el título de la ventana.
    static let title: CGFloat = 150
    /// Lo que se reserva para el estado, sea cual sea el que se ve: si no, los botones aparecían y se iban solos cuando el
    /// agente cambiaba de estado. «En segundo plano…», que es apenas más largo, le saca un poco al título.
    static let status = text(SessionStatus.attention.label(for: .claude)) + 44

    func button(_ title: String) -> CGFloat { Self.text(title) + (isTree ? 54 : 44) }
    func menu(_ title: String) -> CGFloat { Self.text(title) + (isTree ? 66 : 56) }
    /// Con la flechita aparte.
    func split(_ title: String) -> CGFloat { Self.text(title) + (isTree ? 92 : 78) }

    static func text(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: HiveFont.Size.body)]).width.rounded(.up)
    }

    /// El ancho de la barra para una sesión que ocupa `frame` de la ventana, sin los botones de cerrar y minimizar (ni,
    /// en el árbol, el de la barra lateral) si están de su lado. De a 8 puntos: agrandar la ventana no la rehace en cada paso.
    static func room(_ frame: CGRect, isTree: Bool) -> CGFloat {
        ((frame.width - max(0, (isTree ? 140 : 90) - frame.minX) - 16) / 8).rounded(.down) * 8
    }
}

/// El ícono y el nombre a la misma distancia en todos los botones: con el estilo del sistema, los menús los pegan y los
/// demás los separan.
struct BarLabelStyle: LabelStyle {
    /// A los que tienen la flechita aparte los dibuja AppKit con su propia separación: el espacio fino la empareja.
    static func splitTitle(_ title: String) -> String { "\u{2009}" + title }

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
        .font(HiveFont.body)
    }
}

extension LabelStyle where Self == BarLabelStyle {
    static var bar: BarLabelStyle { BarLabelStyle() }
}

/// El aire entre dos grupos. El espacio fijo del sistema es casi el mismo que hay entre dos botones.
struct ToolbarGap: ToolbarContent {
    var placement: ToolbarItemPlacement = .automatic

    var body: some ToolbarContent {
        ToolbarItem(placement: placement) {
            Color.clear.frame(width: 4, height: 1).accessibilityHidden(true)
        }
        .withoutCapsule()
    }
}

/// macOS 26 junta los botones seguidos en una sola cápsula, y con sus nombres dos parecen uno.
struct ToolbarSeam: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26.0, *) { ToolbarSpacer(.fixed) }
    }
}

/// Lleva a la derecha lo que sigue. Con el título a la vista ya lo hace la ventana.
struct ToolbarFlexibleSpace: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.flexible)
        } else {
            ToolbarItem { Spacer() }
        }
    }
}

extension ToolbarContent {
    /// Un dato, no un botón: desde macOS 26, cada cosa de la barra lleva una cápsula de vidrio si no se dice que no.
    @ToolbarContentBuilder func withoutCapsule() -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }

    /// Si no entra todo, es de los primeros que macOS esconde.
    @ToolbarContentBuilder func hidesFirst() -> some ToolbarContent {
        if #available(macOS 26.1, *) {
            visibilityPriority(.low)
        } else {
            self
        }
    }
}

// MARK: - Botones

/// Historial y Cambios: dos botones que se excluyen. Tocar el activo cierra el panel. La cantidad
/// de cambios no va acá: ya está en la barra de abajo («2 cambios»), que abre el mismo panel.
private struct SessionPanelToggles: View {
    @Binding var sidePanel: String
    let shown: Set<SessionBar.Item>

    var body: some View {
        ControlGroup {
            if shown.contains(.history) {
                Toggle(isOn: $sidePanel.shows("history")) {
                    Label("Historial", systemImage: "clock.arrow.circlepath")
                }
                .help("Todo lo que se habló en esta sesión, también lo anterior a cada /clear (\(HiveCommands.Shortcut.history.description))")
            }
            if shown.contains(.changes) {
                Toggle(isOn: $sidePanel.shows("changes")) {
                    Label("Cambios", systemImage: GitCounters.changesSymbol)
                }
                .help("Cambios de git de esta rama (\(HiveCommands.Shortcut.changes.description))")
            }
        }
        .labelStyle(.bar)
    }
}

extension Binding<String> {
    /// Si el panel lateral abierto es `name`: prenderlo cierra el otro.
    func shows(_ name: String) -> Binding<Bool> {
        Binding<Bool>(get: { wrappedValue == name }, set: { wrappedValue = $0 ? name : "" })
    }
}

/// «Nueva sesión»: el clic crea otra del mismo agente en la rama; la flechita deja elegir otro.
private struct NewSessionMenu: View {
    @Environment(AppStore.self) private var store
    let branchId: UUID
    let kind: SessionKind

    var body: some View {
        Menu {
            NewSessionItems(branchId: branchId)
        } label: {
            Label(BarLabelStyle.splitTitle(String(localized: "Nueva sesión")), systemImage: "plus")
        } primaryAction: {
            HiveNavigator.requestNewSession(store, branchId: branchId, kind: kind)
        }
        .labelStyle(.bar)
        .help("Nueva sesión de \(kind.label) en esta rama (con la flechita elegís otro agente)")
    }
}

/// Los comandos del proyecto para esta rama: ejecutar o detener cada uno.
private struct SessionCommandsMenu: View {
    @Environment(AppStore.self) private var store
    let project: Project
    let branch: Branch

    var body: some View {
        let anyRunning = project.commands.contains { store.runningRun(commandId: $0.id, branchId: branch.id) != nil }
        Menu {
            SessionCommandItems(project: project, branch: branch)
        } label: {
            Label("Comandos", systemImage: anyRunning ? "play.circle.fill" : "play.circle")
        }
        .labelStyle(.bar)
        .help(anyRunning ? "Comandos del proyecto (hay alguno corriendo en esta rama)" : "Comandos del proyecto")
    }
}

private struct SessionCommandItems: View {
    @Environment(AppStore.self) private var store
    let project: Project
    let branch: Branch

    var body: some View {
        if project.commands.isEmpty {
            Text("Este proyecto no tiene comandos")
        }
        ForEach(project.commands) { command in
            if let running = store.runningRun(commandId: command.id, branchId: branch.id) {
                Button {
                    store.stopRun(running.id)
                } label: {
                    Label("Detener «\(command.name)»", systemImage: "stop.fill")
                }
            } else {
                Button {
                    store.run(command.id, projectId: project.id, branchId: branch.id)
                } label: {
                    Label("Ejecutar «\(command.name)»", systemImage: "play.fill")
                }
            }
        }
        Divider()
        Button("Editar comandos…") { store.select(.project(project.id)) }
    }
}

// MARK: - Acciones

private struct SessionMoreMenu: View {
    let project: Project
    let branch: Branch
    let session: Session
    let runtime: SessionRuntime
    let site: String?
    let remote: RemoteInfo?
    let status: String
    let context: Double?
    let folded: Set<SessionBar.Item>
    @Binding var sidePanel: String

    var body: some View {
        Menu {
            SessionMoreItems(project: project, branch: branch, session: session, runtime: runtime, site: site, remote: remote,
                             status: status, context: context, folded: folded, sidePanel: $sidePanel)
        } label: {
            Label("Acciones", systemImage: "ellipsis.circle")
        }
        .labelStyle(.bar)
        .help("Más acciones de la sesión")
    }
}

/// Lo menos frecuente de la sesión y, arriba de todo, los botones que no entraron en la barra.
struct SessionMoreItems: View {
    @Environment(AppStore.self) private var store
    @AppStorage("layout") private var layout: HiveLayout = .tree
    let project: Project
    let branch: Branch
    let session: Session
    let runtime: SessionRuntime
    let site: String?
    let remote: RemoteInfo?
    let status: String
    let context: Double?
    let folded: Set<SessionBar.Item>
    @Binding var sidePanel: String

    var body: some View {
        if !folded.isEmpty {
            foldedItems
            Divider()
        }
        if layout == .compact || folded.contains(.newSession) {
            Button("Nueva sesión de \(session.kind.defaultName)") {
                HiveNavigator.requestNewSession(store, branchId: branch.id, kind: session.kind)
            }
            .hiveShortcut(.newSession)
        }
        if runtime.isRunning {
            Button(session.kind.isAgent ? "Reiniciar (retoma la conversación)" : "Reiniciar la terminal") {
                store.requestRestart(session.id)
            }
            .hiveShortcut(.restart)
        }
        Divider()
        Button("Buscar en la terminal…") { HiveNavigator.find(.showFindInterface, store: store) }
            .hiveShortcut(.find)
            .disabled(runtime.terminal == nil)
        Button("Copiar todo el texto de la terminal") {
            ExternalApps.copyToPasteboard(runtime.terminal?.fullText() ?? "")
        }
        .disabled(runtime.terminal == nil)
        Button("Guardar como .txt…") { saveText() }
            .disabled(runtime.terminal == nil)
        Menu("Abrir en") {
            OpenInItems(path: project.directory(for: branch))
        }
        Divider()
        SecondOpinionItems(session: session)
        HandoffItems(session: session)
        Divider()
        if runtime.isRunning {
            Button("Detener") { store.requestStop(session.id) }
                .hiveShortcut(.stop)
        }
        Button("Archivar") { store.requestArchive(session.id) }
            .hiveShortcut(.archive)
        Divider()
        Button(layout == .tree ? "Cambiar a la vista compacta" : "Cambiar a la vista de árbol") { layout = layout.other }
    }

    /// En el orden de la barra.
    @ViewBuilder private var foldedItems: some View {
        if folded.contains(.status) {
            Text(status)
        }
        if folded.contains(.context), let context {
            Text(UsageBadge.helpText(context))
        }
        if folded.contains(.history) {
            Toggle("Historial", isOn: $sidePanel.shows("history")).hiveShortcut(.history)
        }
        if folded.contains(.changes) {
            Toggle("Cambios", isOn: $sidePanel.shows("changes")).hiveShortcut(.changes)
        }
        if folded.contains(.newSession) {
            Menu("Nueva sesión de…") { NewSessionItems(branchId: branch.id) }
        }
        if folded.contains(.commands) {
            Menu("Comandos") { SessionCommandItems(project: project, branch: branch) }
        }
        if folded.contains(.site), let site {
            Button("Abrir sitio") { BrowserLink.open(site) }
            Button("Copiar la URL del sitio") { ExternalApps.copyToPasteboard(site) }
        }
        if folded.contains(.remote), let remote {
            RemoteActionsMenu(project: project, branch: branch, info: remote)
        }
    }

    private func saveText() {
        guard let text = runtime.terminal?.fullText() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(session.name).txt"
        panel.prompt = String(localized: "Guardar")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            store.alert = AppAlert(title: String(localized: "No pude guardar el texto"), message: error.localizedDescription)
        }
    }
}
