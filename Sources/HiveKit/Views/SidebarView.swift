import AppKit
import HiveCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppStore.self) private var store
    @State private var dropTargeted = false
    /// El árbol se arma plegado y se despliega al aparecer. Si se arma desplegado por segunda vez (al volver de la vista
    /// compacta), en macOS 27 queda una fila repetida y al elegir una sesión AppKit cierra la app.
    @State private var built = false

    var body: some View {
        // El mismo orden que el riel y que ⌃⌘1…⌃⌘9: fijados, activos de hoy, apagados y «Terminales».
        // Cada grupo se reordena arrastrando dentro de él (fijar es con el menú).
        let items = store.visibleProjects
        let pinned = items.filter { $0.group == .pinned }
        List(selection: Binding(get: { store.selection }, set: pick)) {
            projectRows(pinned, group: .pinned)
            if !pinned.isEmpty && items.contains(where: { $0.group == .active || $0.group == .idle }) {
                PinnedDivider()
            }
            projectRows(items.filter { $0.group == .active }, group: .active)
            projectRows(items.filter { $0.group == .idle }, group: .idle)

            if let scratchItem = items.last(where: { $0.group == .scratch }), let branch = scratchItem.project.branches.first {
                let scratch = scratchItem.project
                Section {
                    DisclosureGroup(isExpanded: expansion(scratch.id)) {
                        ForEach(branch.activeSessions) { session in
                            SessionRow(project: scratch, branch: branch, session: session)
                                .tag(SidebarItem.session(session.id))
                                .contextMenu { SessionMenu(project: scratch, branch: branch, session: session) }
                        }
                        .onMove { store.moveSessions(in: branch.id, from: $0, to: $1) }
                    } label: {
                        ProjectRow(project: scratch, isActive: scratchItem.isActive)
                            .tag(SidebarItem.project(scratch.id))
                            .contextMenu { ScratchMenu(project: scratch, branch: branch) }
                    }
                }
            }
            AwayProjectsSection()
        }
        .listStyle(.sidebar)
        .onAppear { built = true }
        // ⏎ en una sesión: pasar a escribirle (las flechas solo la muestran, sin sacarle el foco al sidebar).
        .onKeyPress(.return) {
            guard case .session(let id)? = store.selection else { return .ignored }
            store.requestTerminalFocus(id)
            return .handled
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HomeRow()
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 4)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                UpdateReadyButton(insets: EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
                // Los límites de las cuentas y el acceso al panel de IAs.
                UsageSummary(insets: EdgeInsets(top: 0, leading: 0, bottom: 10, trailing: 0))
                HStack {
                    Button {
                        store.addProjectInteractive()
                    } label: {
                        Label("Agregar proyecto", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Agregar un repositorio (también podés arrastrar carpetas acá)")
                    Spacer()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        // Soltar carpetas en el sidebar las agrega como proyectos.
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter(Self.isFolder)
            guard !folders.isEmpty else { return false }
            Task { for folder in folders { await store.addProject(at: folder.path) } }
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        // Con el puntero encima, los proyectos no cambian de lugar solos: el clic cae donde apuntás.
        .onHover { store.holdProjectOrder($0) }
        .onDisappear { store.holdProjectOrder(false) }
    }

    /// Con las flechas el teclado se queda en el árbol.
    private func pick(_ item: SidebarItem?) {
        if case .session(let id)? = item, TerminalHostView.isRecentClick(store.environment.currentEvent()) {
            store.openByClick(id)
        } else {
            store.select(item)
        }
    }

    private func projectRows(_ items: [ProjectOrdering.Item], group: ProjectOrdering.Group) -> some View {
        ForEach(items) { item in
            ProjectNode(project: item.project, isActive: item.isActive, built: built)
        }
        .onMove { store.moveProjects(in: group, from: $0, to: $1) }
    }

    private func expansion(_ id: UUID) -> Binding<Bool> {
        Binding(get: { built && store.isExpanded(id) }, set: { store.setExpanded(id, $0) })
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return url.isFileURL && FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

// MARK: - Filas

/// Un proyecto del árbol con sus ramas y sesiones.
private struct ProjectNode: View {
    @Environment(AppStore.self) private var store
    let project: Project
    let isActive: Bool
    let built: Bool

    var body: some View {
        DisclosureGroup(isExpanded: expansion(project.id)) {
            ForEach(project.branches) { branch in
                DisclosureGroup(isExpanded: expansion(branch.id)) {
                    ForEach(branch.activeSessions) { session in
                        SessionRow(project: project, branch: branch, session: session)
                            .tag(SidebarItem.session(session.id))
                            .contextMenu { SessionMenu(project: project, branch: branch, session: session) }
                    }
                    .onMove { store.moveSessions(in: branch.id, from: $0, to: $1) }
                } label: {
                    BranchRow(project: project, branch: branch)
                        .tag(SidebarItem.branch(branch.id))
                        .contextMenu { BranchMenu(project: project, branch: branch) }
                }
            }
            .onMove { store.moveBranches(in: project.id, from: $0, to: $1) }
        } label: {
            ProjectRow(project: project, isActive: isActive)
                .tag(SidebarItem.project(project.id))
                .contextMenu { ProjectMenu(project: project) }
        }
    }

    private func expansion(_ id: UUID) -> Binding<Bool> {
        Binding(get: { built && store.isExpanded(id) }, set: { store.setExpanded(id, $0) })
    }
}

/// Divisor fino entre los proyectos fijados y el resto (no se elige ni se arrastra).
private struct PinnedDivider: View {
    var body: some View {
        Divider()
            .padding(.horizontal, 4)
            .selectionDisabled()
            .accessibilityHidden(true)
    }
}

/// Fila fija de arriba: vuelve al Inicio y dice cuántas sesiones te esperan.
private struct HomeRow: View {
    @Environment(AppStore.self) private var store
    @State private var hovering = false

    var body: some View {
        let activity = store.activity(of: store.projects.flatMap(\.activeSessions))
        let selected = store.selection == nil
        Button {
            store.select(nil)
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
                Text("Inicio")
                    .font(HiveFont.heading)
                Spacer(minLength: 4)
                ActivityBadge(activity: activity)
                    .help(ActivityBadge.accessibilityText(activity) ?? "")
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background {
                NavigationSelectionBackground(selected: selected, hovering: hovering, cornerRadius: 6)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Las sesiones que te esperan, en todos los proyectos")
        .accessibilityLabel(ActivityBadge.homeAccessibilityText(activity))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ProjectRow: View {
    @Environment(AppStore.self) private var store
    let project: Project
    /// Tiene algo prendido o se usó hoy. Si no, se ve atenuado, como en el riel.
    var isActive = true
    @State private var hovering = false

    var body: some View {
        let activity = store.activity(of: project)
        let current = store.currentProjectId == project.id
        // Con el proyecto abierto, cada sesión ya muestra su estado: el globito sería repetirlo.
        let showsBadge = !store.isExpanded(project.id) && activity.waitingForYou > 0
        // Como en el riel: no se atenúa si estás adentro (el proyecto, una rama o una sesión suya).
        let dimmed = DimmedProject.dims(isActive: isActive, isCurrent: current, hovering: hovering)
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                ProjectTile(project: project, size: 20, activity: activity)
                    .padding(2)
                Text(project.name)
                    .fontWeight(current ? .bold : .semibold)
                    .lineLimit(1)
            }
            .dimmedProject(dimmed)
            Spacer(minLength: 4)
            if current {
                Text("Actual")
                    .font(HiveFont.meta)
                    .accessibilityHidden(true)
            }
            if hovering && !project.isScratch {
                Button {
                    store.newBranchTarget = NewBranchTarget(id: project.id)
                } label: {
                    Image(systemName: "plus")
                        .font(HiveFont.meta.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .help("Nueva rama…")
                .accessibilityLabel("Nueva rama en \(project.name)")
            } else if showsBadge {
                ActivityBadge(activity: activity)
                    .help(ActivityBadge.accessibilityText(activity) ?? "")
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background {
            // También cuando estás dentro de una de sus ramas o conversaciones.
            NavigationSelectionBackground(selected: current, cornerRadius: 6)
        }
        .background(NoSystemSelection())
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(project.path.tildePath)
        .accessibilityElement(children: .combine)
        // Lo mismo que dice el riel, con «Proyecto» delante: en el árbol también hay ramas y sesiones.
        .accessibilityLabel(ActivityBadge.projectAccessibilityLabel(String(localized: "Proyecto \(project.name)"), pinned: project.pinned,
                                                                    activity: activity, isActive: isActive))
        .accessibilityValue(ActivityBadge.projectAccessibilityValue(activity))
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

private struct BranchRow: View {
    @Environment(AppStore.self) private var store
    let project: Project
    let branch: Branch
    @State private var hovering = false

    var body: some View {
        let active = store.isActive(branch, in: project)
        let status = store.gitStatus(for: branch, in: project)
        let tint = (branch.color ?? project.tint).color
        // Lo sabe la revisión de git (en segundo plano): mirar el disco acá sería hacerlo en cada dibujo.
        let missing = store.isMissing(branch)
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.branch")
                .foregroundStyle(tint)
                .opacity(active ? 1 : 0.45)
            Text(branch.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(active ? .primary : .secondary)
            if branch.mode == .worktree {
                Image(systemName: "square.on.square.dashed")
                    .font(HiveFont.meta)
                    .foregroundStyle(.secondary)
                    .help("Worktree")
            }
            Spacer(minLength: 4)
            if missing {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.danger)
            }
            if hovering {
                Menu {
                    NewSessionItems(branchId: branch.id)
                } label: {
                    Image(systemName: "plus")
                        .font(HiveFont.meta.weight(.semibold))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Nueva sesión en \(branch.name)")
                .accessibilityLabel("Nueva sesión en \(branch.name)")
            } else {
                if let status {
                    GitCounters(status: status)
                }
                // Con la rama abierta, cada sesión ya muestra su estado.
                if !store.isExpanded(branch.id) {
                    AggregateIndicator(sessions: branch.activeSessions)
                }
            }
        }
        // La placa empieza después de la flechita que la despliega.
        .padding(.leading, 4)
        .openRow(store.selection == .branch(branch.id), leading: 2)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(helpText(active: active, missing: missing))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(active: active, missing: missing, status: status))
    }

    private func helpText(active: Bool, missing: Bool) -> String {
        if missing {
            return String(localized: "La carpeta del worktree ya no existe: \(branch.worktreePath?.tildePath ?? ""). La rama se va sola de Havebee cuando termine lo que corre ahí.")
        }
        if branch.mode == .worktree { return String(localized: "Worktree en \(branch.worktreePath?.tildePath ?? "")") }
        if active { return String(localized: "Activa en la carpeta principal") }
        let head = store.mainHeads[project.id] ?? ""
        return String(localized: "Inactiva: la carpeta principal está en «\(head)»")
    }

    private func accessibilityText(active: Bool, missing: Bool, status: GitStatus?) -> String {
        var parts = [String(localized: "Rama \(branch.name)")]
        if branch.mode == .worktree { parts.append("worktree") } else if !active { parts.append(String(localized: "inactiva")) }
        if missing { parts.append(String(localized: "la carpeta ya no existe")) }
        if let status, !status.isClean { parts.append(GitCounters.description(status)) }
        if let text = store.activity(of: branch.activeSessions).ring.accessibilityText { parts.append(text) }
        return parts.joined(separator: ", ")
    }
}

struct SessionRow: View {
    @Environment(AppStore.self) private var store
    let project: Project
    let branch: Branch
    let session: Session

    var body: some View {
        let rt = store.runtimes[session.id]
        let drift = store.agentDrift(session.id)
        let selected = store.selection == .session(session.id)
        let side = store.openPair?.side(of: session.id)
        HStack(spacing: 7) {
            if let side { PaneSideIcon(side: side) }
            AgentLogo(kind: session.kind, size: 15)
            Text(SessionTitle.shown(session, running: rt?.runningCommand))
                .lineLimit(1)
            // El agente se pasó a otra rama: la sesión sigue acá, pero trabaja allá.
            if let drift {
                DriftedBranch(drift: drift, maxLength: 16)
                    .font(HiveFont.meta)
            }
            Spacer(minLength: 4)
            if let home = session.elsewhere {
                Image(systemName: "desktopcomputer")
                    .font(HiveFont.meta)
                    .foregroundStyle(.secondary)
                    .help("En «\(store.account.deviceName(for: home))»")
            } else if session.sentAway != nil {
                Image(systemName: "icloud.and.arrow.up")
                    .font(HiveFont.meta)
                    .foregroundStyle(.secondary)
                    .help("En tu otro dispositivo")
            } else if let rt {
                StatusIndicator(status: rt.status, unseen: rt.unseen, kind: session.kind, background: rt.backgroundAgents > 0)
            }
        }
        .openRow(selected, beside: side != nil && !selected)
        .background {
            // Toda la fila, también la sangría.
            OptionClick { store.viewBeside(session.id) }
                .padding(.vertical, -8)
                .padding(.horizontal, -60)
        }
        // Al pasar el mouse, lo que pide el agente si espera tu permiso o por qué se cortó (o dónde trabaja).
        .help(rt?.status.explained(by: rt?.headline, kind: session.kind) ?? drift.map { DriftedBranch.description($0, from: branch) } ?? "")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(rt, drift: drift, side: side))
    }

    private func accessibilityText(_ rt: SessionRuntime?, drift: AgentDrift?, side: SessionPair.Side?) -> String {
        var parts = [session.name, session.kind.label]
        if let side { parts.append(side.paneName.lowercased()) }
        if let command = rt?.runningCommand { parts.append(String(localized: "corriendo \(command)")) }
        if let drift { parts.append(String(localized: "el agente trabaja en \(drift.branchName)")) }
        if session.sentAway != nil { parts.append(String(localized: "en tu otro dispositivo")) }
        if let home = session.elsewhere { parts.append(String(localized: "en \(store.account.deviceName(for: home))")) }
        if let rt, rt.status != .dormant {
            parts.append(StatusIndicator.accessibilityText(status: rt.status, unseen: rt.unseen, kind: session.kind, background: rt.backgroundAgents > 0))
        }
        var text = parts.joined(separator: ", ")
        if let notice = rt?.status.explained(by: rt?.headline, kind: session.kind) { text += ". " + notice }
        return text
    }
}

private extension View {
    /// La rama o la sesión que tenés abierta: la misma placa que su proyecto, y termina donde la de él.
    /// `beside`: la sesión que se ve al lado de la que tiene el teclado, solo con el contorno, como en las pestañas.
    func openRow(_ open: Bool, beside: Bool = false, leading: CGFloat = 6) -> some View {
        padding(.trailing, 4)
            .background {
                NavigationSelectionBackground(selected: open, beside: beside, cornerRadius: 6)
                    .padding(.leading, -leading)
                    .padding(.vertical, -4)
            }
    }
}

/// Apaga el resaltado que la lista le pone a la fila elegida: azul con el foco, y casi invisible con el foco en la
/// terminal. Lo abierto ya lo marcan las filas, siempre igual.
private struct NoSystemSelection: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        /// Los clics siguen siendo de la fila.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var view: NSView? = self
            while let current = view, !(current is NSTableView) { view = current.superview }
            (view as? NSTableView)?.selectionHighlightStyle = .none
        }
    }
}

// MARK: - Menús contextuales

struct ProjectMenu: View {
    @Environment(AppStore.self) private var store
    let project: Project

    var body: some View {
        Button("Nueva rama…") { store.newBranchTarget = NewBranchTarget(id: project.id) }
        Divider()
        // Fijado: arriba de todo en el riel y en el árbol, aunque hoy no lo uses.
        Button(project.pinned ? "Dejar de fijar" : "Fijar arriba") { store.setPinned(!project.pinned, project: project.id) }
        MoveItems(item: .project(project.id))
        Divider()
        Button("Personalizar…") { store.customizeTarget = CustomizeTarget(id: project.id) }
        TintColorMenu { color in if let color { store.setColor(color, project: project.id) } }
        Divider()
        OpenInItems(path: project.path)
        Divider()
        Button("Renombrar…") { store.beginRename(.project(project.id)) }
        Button("Quitar proyecto…") { store.requestRemoval(.project(project.id)) }
    }
}

struct BranchMenu: View {
    @Environment(AppStore.self) private var store
    let project: Project
    let branch: Branch

    var body: some View {
        NewSessionItems(branchId: branch.id)
        if !store.isActive(branch, in: project) {
            Divider()
            Button("Hacer checkout en la carpeta principal") { store.requestCheckout(branchId: branch.id) }
        }
        Divider()
        TintColorMenu(defaultTitle: String(localized: "Color del proyecto")) { store.setColor($0, branch: branch.id) }
        MoveItems(item: .branch(branch.id))
        Divider()
        OpenInItems(path: project.directory(for: branch))
        Divider()
        Button(Self.removalTitle(branch)) { store.requestRemoval(.branch(branch.id)) }
    }

    /// Con un worktree abre la hoja, que además puede borrar la carpeta y la rama; sin él, solo la saca de Havebee.
    static func removalTitle(_ branch: Branch) -> String {
        branch.mode == .worktree ? WorktreeRemovalSheet.title + "…" : String(localized: "Quitar rama…")
    }
}

struct SessionMenu: View {
    @Environment(AppStore.self) private var store
    let project: Project
    let branch: Branch
    let session: Session
    /// Sale de una pestaña de la vista compacta (y no del árbol o de una tarjeta).
    var isTab = false

    var body: some View {
        let rt = store.runtimes[session.id]
        if store.openPair?.contains(session.id) == true {
            Button("Cerrar el panel de al lado") { store.toggleBeside() }
            Divider()
        } else if store.canViewBeside(session.id) {
            Button("Ver al lado") { store.viewBeside(session.id) }
            Divider()
        }
        Button("Renombrar…") { store.beginRename(.session(session.id)) }
        if rt?.isRunning == true {
            Button("Reiniciar") { store.requestRestart(session.id) }
            Button("Detener") { store.requestStop(session.id) }
        } else if rt?.status.isExited == true {
            Button("Reanudar") { store.relaunch(session.id) }
        }
        if isTab {
            TabMoveItems(id: session.id)
            if store.canResetTabOrder(project) {
                Button("Volver al orden por rama") { store.resetTabOrder(project.id) }
            }
        } else {
            MoveItems(item: .session(session.id))
        }
        Divider()
        SecondOpinionItems(session: session)
        HandoffItems(session: session)
        Divider()
        Button("Archivar") { store.requestArchive(session.id) }
        Button("Eliminar sesión…") { store.requestRemoval(.session(session.id)) }
    }
}

/// «Pedir segunda opinión a Codex…» (o a Claude), solo si está instalado.
struct SecondOpinionItems: View {
    @Environment(AppStore.self) private var store
    let session: Session

    var body: some View {
        let availability = AgentAvailability.shared(for: store)
        ForEach(session.secondOpinionAgents.filter(availability.isInstalled)) { kind in
            Button("Pedir segunda opinión a \(kind.defaultName)…") { store.openSecondOpinion(on: session.id, from: kind) }
        }
    }
}

/// «Seguir en otro dispositivo…», o «Retomar acá igual» si ya la pasaste.
struct HandoffItems: View {
    @Environment(AppStore.self) private var store
    let session: Session

    var body: some View {
        if session.elsewhere != nil {
            // Vive en otra computadora de la cuenta: se sigue con «Seguir acá», en la sesión.
        } else if session.sentAway == nil {
            if store.offersHandoff {
                Button("Seguir en otro dispositivo…") { store.openSendToOtherMac([session.id]) }
            }
        } else {
            Button("Retomar acá igual") { store.resumeHere(session.id) }
        }
    }
}

/// Menú del proyecto «Terminales».
struct ScratchMenu: View {
    let project: Project
    let branch: Branch

    var body: some View {
        NewSessionItems(branchId: branch.id)
        Divider()
        OpenInItems(path: project.path)
    }
}

/// «Subir» / «Bajar»: alternativa a arrastrar en el sidebar (un proyecto, dentro de su grupo).
struct MoveItems: View {
    @Environment(AppStore.self) private var store
    let item: SidebarItem

    var body: some View {
        let position = store.position(of: item)
        Button("Subir") { store.move(item, by: -1) }
            .disabled((position?.index ?? 0) == 0)
        Button("Bajar") { store.move(item, by: 1) }
            .disabled(position.map { $0.index >= $0.count - 1 } ?? true)
    }
}

/// Lo mismo para una pestaña: va de costado, y también entre las de otra rama.
struct TabMoveItems: View {
    @Environment(AppStore.self) private var store
    let id: UUID

    var body: some View {
        let position = store.tabPosition(of: id)
        let isFirst = (position?.index ?? 0) == 0
        Button("Mover a la izquierda") { store.moveTab(id, by: -1) }
            .disabled(isFirst)
        Button("Mover a la derecha") { store.moveTab(id, by: 1) }
            .disabled(position.map { $0.index >= $0.count - 1 } ?? true)
        Button("Poner primera") { store.moveTab(id, to: 0) }
            .disabled(isFirst)
    }
}

struct NewSessionItems: View {
    @Environment(AppStore.self) private var store
    let branchId: UUID

    var body: some View {
        let availability = AgentAvailability.shared(for: store)
        // Los ítems de un agente sin instalar no se pueden tocar para volver a revisar: se revisa
        // al armar el menú (como mucho cada 10 s; el resultado llega al toque).
        let _ = availability.refreshIfStale()
        ForEach(SessionKind.allCases) { kind in
            let installed = availability.isInstalled(kind)
            Button {
                store.requestNewSession(branchId: branchId, kind: kind)
            } label: {
                Label {
                    Text(installed ? "Nueva sesión de \(kind.label)" : "Nueva sesión de \(kind.label) (no instalado)")
                } icon: {
                    Image(nsImage: AgentLogo.menuImage(kind))
                }
            }
            .disabled(!installed)
        }
        Divider()
        Button {
            store.openNewSession(branchId: branchId, kind: HiveNavigator.selectedSession(store)?.session.kind ?? .claude)
        } label: {
            Label("Nueva sesión con un pedido…", systemImage: "square.and.pencil")
        }
    }
}

/// Submenú «Color» con la paleta de proyectos (y, si se pasa, una opción para volver al color por defecto).
struct TintColorMenu: View {
    var title = String(localized: "Color")
    /// Título de la opción que vuelve al color por defecto (nil para no ofrecerla).
    var defaultTitle: String?
    let onSelect: (TintColor?) -> Void

    var body: some View {
        Menu(title) {
            if let defaultTitle {
                Button(defaultTitle) { onSelect(nil) }
                Divider()
            }
            ForEach(TintColor.allCases) { color in
                Button {
                    onSelect(color)
                } label: {
                    Label { Text(color.label) } icon: { Image(nsImage: color.swatch) }
                }
            }
        }
    }
}

struct OpenInItems: View {
    let path: String

    var body: some View {
        Button("Mostrar en Finder") { ExternalApps.revealInFinder(path) }
        ForEach(ExternalApps.editors + ExternalApps.terminals) { app in
            Button {
                ExternalApps.open(path, with: app)
            } label: {
                Label { Text("Abrir en \(app.name)") } icon: { Image(nsImage: ExternalApps.icon(app)) }
            }
        }
        Button("Copiar ruta") { ExternalApps.copyToPasteboard(path) }
    }
}
