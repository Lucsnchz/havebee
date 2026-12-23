import HiveCore
import SwiftUI

/// Alto mínimo de las tarjetas de rama (y de «Nueva rama», para que la fila quede pareja).
private let branchCardHeight: CGFloat = 76

/// Resumen de un proyecto: sus ramas (lo de todos los días), Laravel y agentes, los comandos y los MCP.
struct ProjectDetailView: View {
    @Environment(AppStore.self) private var store
    let projectId: UUID
    @Environment(\.hiveNow) private var fixedNow

    var body: some View {
        if let project = store.project(projectId) {
            let head = store.mainHeads[project.id] ?? ""
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    ProjectHeader(project: project, head: head)

                    if !head.isEmpty && !project.branches.contains(where: { $0.mode == .main && $0.name == head }) {
                        Callout(icon: "info.circle.fill", color: Theme.info,
                                title: String(localized: "«\(head)» no está en Havebee"),
                                text: String(localized: "Es la rama que tiene ahora la carpeta principal."),
                                action: (String(localized: "Agregar"), {
                                    Task {
                                        _ = await store.createBranch(NewBranchRequest(projectId: project.id, name: head, isNew: false,
                                                                                      base: "", mode: .main, firstSession: nil))
                                    }
                                }))
                    }

                    DetailSection(String(localized: "Carpeta principal y worktrees")) {
                        LazyVGrid(columns: HiveCard.gridColumns, alignment: .leading, spacing: 12) {
                            ForEach(project.branches.filter { $0.mode == .worktree || $0.name == head }) { branch in
                                BranchCard(project: project, branch: branch)
                            }
                            NewBranchCard { store.newBranchTarget = NewBranchTarget(id: project.id) }
                        }
                        if let note = staleNote(project) {
                            Text(note)
                                .font(HiveFont.meta)
                                .foregroundStyle(Theme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if let catalog = store.repositoryBranches[project.id] {
                        if !catalog.withoutWorktree.isEmpty {
                            DetailSection(String(localized: "Ramas sin worktree")) {
                                branchList(catalog.withoutWorktree, project: project, remote: false)
                            }
                        }
                        if !catalog.remoteOnly.isEmpty {
                            DetailSection(String(localized: "Ramas remotas")) {
                                branchList(catalog.remoteOnly, project: project, remote: true)
                            }
                        }
                    }

                    if !project.isScratch {
                        DetailSection(String(localized: "Revisión")) { ReviewSection(project: project) }
                    }

                    if LaravelKitSection.isLaravel(project.path) {
                        DetailSection(String(localized: "Laravel y agentes")) {
                            LaravelKitSection(project: project)
                                .id(project.id)
                        }
                    }

                    DetailSection(String(localized: "Comandos"), trailing: {
                        SectionAddButton(help: String(localized: "Agregar un comando")) {
                            store.commandEditor = CommandEditorTarget(projectId: project.id, commandId: nil)
                        }
                    }) {
                        // El «Agregar» va en el título de la sección: no repetirlo abajo.
                        CommandsSection(project: project, showsAddButton: false)
                    }

                    DetailSection("MCP", trailing: {
                        SectionAddButton(help: String(localized: "Agregar un servidor MCP")) {
                            store.mcpEditor = MCPEditorTarget(projectId: project.id, serverName: nil)
                        }
                    }) {
                        MCPSection(project: project, showsAddButton: false)
                    }
                }
                .padding(28)
                .frame(maxWidth: 880, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(project.name)
            .task(id: project.id) {
                store.refreshGitChanges()
                await store.refreshMergedBranches(project.id)
            }
            .navigationSubtitle(head.isEmpty ? "HEAD desacoplado" : "en \(head)")
            .toolbar {
                ToolbarFlexibleSpace()
                ToolbarItem {
                    Button {
                        store.newBranchTarget = NewBranchTarget(id: project.id)
                    } label: {
                        Label("Nueva rama", systemImage: "plus")
                    }
                    .labelStyle(.bar)
                    .help("Nueva rama o worktree")
                }
                ToolbarSeam()
                ToolbarItem {
                    Button {
                        store.customizeTarget = CustomizeTarget(id: project.id)
                    } label: {
                        Label("Personalizar", systemImage: "paintpalette")
                    }
                    .labelStyle(.bar)
                    .help("Color e ícono del proyecto")
                }
                ToolbarItem {
                    OpenInMenu(path: project.path)
                        .labelStyle(.bar)
                }
            }
        }
    }

    /// De cuándo es lo que se comparó, si es viejo y alguna rama puede haberse mergeado después.
    private func staleNote(_ project: Project) -> String? {
        let now = fixedNow ?? Date()
        guard let merged = store.mergedBranches[project.id], let date = merged.lastFetch, merged.isStale(now: now),
              project.branches.contains(where: {
                  $0.mode == .worktree && merged.marks[$0.name] == nil && !MainBranch.isProtected($0.name, main: merged.main)
              }) else { return nil }
        return String(localized: "Última vez que trajiste cambios: \(RelativeTime.string(date, relativeTo: now)). Lo que se mergeó en \(merged.main) después todavía no figura acá.")
    }

    private func branchList(_ refs: [String], project: Project, remote: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(refs, id: \.self) { ref in
                HStack(spacing: 12) {
                    Image(systemName: remote ? "cloud" : "arrow.triangle.branch").foregroundStyle(.secondary)
                    Text(ref).font(HiveFont.secondary).textSelection(.enabled)
                    Spacer(minLength: 12)
                    if !remote, let branch = project.branches.first(where: { $0.name == ref }), !branch.sessions.isEmpty {
                        Button("Sesiones") { store.select(.branch(branch.id)) }.buttonStyle(.borderless)
                    }
                    Button("Crear worktree…") { store.newBranchTarget = NewBranchTarget(id: project.id, initialBranch: ref) }
                        .controlSize(.small)
                }
                .padding(12)
                if ref != refs.last { Divider() }
            }
        }
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct ProjectHeader: View {
    @Environment(AppStore.self) private var store
    let project: Project
    let head: String

    var body: some View {
        let activity = store.activity(of: project)
        HStack(alignment: .center, spacing: 16) {
            Button {
                store.customizeTarget = CustomizeTarget(id: project.id)
            } label: {
                // El globito suma el «!» de permiso: el aro naranja y el verde solo se distinguen por el color.
                ProjectTile(project: project, size: 56, activity: activity, showsBadge: true)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .help(ActivityBadge.help(activity, action: String(localized: "Personalizar color e ícono")))
            .accessibilityLabel("Personalizar color e ícono de \(project.name)")
            VStack(alignment: .leading, spacing: 4) {
                Text(project.name)
                    .font(HiveFont.title)
                    .textSelection(.enabled)
                Text("Carpeta principal en «\(head.isEmpty ? String(localized: "HEAD desacoplado") : head)»")
                    .font(HiveFont.secondary)
                    .foregroundStyle(.secondary)
                CopyablePath(path: project.path)
            }
        }
    }
}

/// «+ Agregar» chico, para el encabezado de una sección.
struct SectionAddButton: View {
    var title = String(localized: "Agregar")
    var help = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "plus")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .font(HiveFont.secondary.weight(.medium))
        .help(help)
    }
}

struct BranchCard: View {
    @Environment(AppStore.self) private var store
    let project: Project
    let branch: Branch

    var body: some View {
        let active = store.isActive(branch, in: project)
        let status = store.gitStatus(for: branch, in: project)
        let tint = (branch.color ?? project.tint).color
        let mark = store.mergedBranches[project.id].flatMap { merged in merged.marks[branch.name].map { MergedMark($0, main: merged.main) } }
        VStack(spacing: 0) {
            Button {
                store.select(.branch(branch.id))
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.branch")
                            .foregroundStyle(tint)
                            .opacity(active ? 1 : 0.45)
                        Text(branch.name)
                            .font(HiveFont.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(active ? .primary : .secondary)
                        Spacer(minLength: 6)
                        Text(modeLabel(active: active))
                            .font(HiveFont.meta.weight(.medium))
                            .foregroundStyle(store.isMissing(branch) ? Theme.danger : Theme.secondaryText)
                    }
                    HStack(spacing: 8) {
                        if let status {
                            if status.isClean {
                                Text("Sin cambios").font(HiveFont.meta).foregroundStyle(Theme.secondaryText)
                            } else {
                                GitCounters(status: status)
                            }
                        } else {
                            Text(active ? "—" : "Sin checkout").font(HiveFont.meta).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer(minLength: 6)
                        SessionFaces(branch: branch)
                    }
                    .frame(height: 22)
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: branchCardHeight, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityText(active: active, status: status, mark: mark))
            .accessibilityHint("Abre la rama")
            if let mark {
                Divider().padding(.horizontal, 14)
                HStack(spacing: 8) {
                    Label(mark.text, systemImage: mark.symbol)
                        .font(HiveFont.meta)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(mark.help)
                        .accessibilityHidden(true)
                    if branch.mode == .worktree {
                        Button(BranchMenu.removalTitle(branch)) { store.requestRemoval(.branch(branch.id)) }
                            .controlSize(.small)
                            .fixedSize()
                            .help("Cerrar el worktree y, si querés, borrar la rama local. Primero te muestra qué se pierde.")
                            .accessibilityLabel("Terminar rama \(branch.name)…")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .hiveCard(interactive: true)
        .contextMenu { BranchMenu(project: project, branch: branch) }
    }

    /// Lo mismo que dice el encabezado de la rama: «Worktree», «Carpeta principal», «Inactiva» o «Sin carpeta».
    private func modeLabel(active: Bool) -> String {
        // Inactiva o bloqueada por un rebase se leen igual: no hace falta mirar la carpeta principal.
        BranchSituation.of(mode: branch.mode, active: active, missing: store.isMissing(branch), mainBusy: false).label
    }

    private func accessibilityText(active: Bool, status: GitStatus?, mark: MergedMark?) -> String {
        var parts = [String(localized: "Rama \(branch.name)"), modeLabel(active: active)]
        if let mark { parts.append(mark.text) }
        if let status { parts.append(status.isClean ? String(localized: "sin cambios") : GitCounters.description(status)) }
        let sessions = branch.activeSessions.count
        if sessions > 0 { parts.append(sessions == 1 ? String(localized: "1 sesión") : String(localized: "\(sessions) sesiones")) }
        let ring = store.activity(of: branch.activeSessions).ring
        if let text = ring.accessibilityText { parts.append(text) }
        return parts.joined(separator: ", ")
    }
}

/// Lo que dice la tarjeta de una rama que ya está en la principal, o que puede estarlo.
struct MergedMark {
    let text: String
    let symbol: String
    let help: String

    init(_ mark: MergedBranches.Mark, main: String) {
        switch mark {
        case .merged:
            text = String(localized: "Ya está en \(main)")
            symbol = "checkmark.circle"
            help = String(localized: "Todos sus commits están en \(main). Si no la usás más, podés terminarla.")
        case .mergedLocally:
            text = String(localized: "Ya está en tu \(main), sin publicar")
            symbol = "checkmark.circle"
            help = String(localized: "Todos sus commits están en tu copia de \(main), que tiene cosas que el remoto todavía no.")
        case .unverified:
            text = String(localized: "No pude comprobar si está en \(main)")
            symbol = "questionmark.circle"
            help = String(localized: "Su rama remota ya no existe, pero sus commits no figuran en \(main). Pasa cuando el MR los junta en uno (squash), o si se cerró sin mergear.")
        }
    }
}

/// Los logos de las sesiones de una rama, con el ícono de su estado si algo se destaca (el mismo
/// de la fila del sidebar: «!», el punto verde o el arco que gira).
private struct SessionFaces: View {
    @Environment(AppStore.self) private var store
    let branch: Branch

    var body: some View {
        HStack(spacing: -3) {
            ForEach(branch.activeSessions.prefix(6)) { session in
                AgentLogo(kind: session.kind, size: 16)
                    .padding(3)
                    .background(Color(nsColor: .windowBackgroundColor), in: Circle())
                    .overlay(alignment: .bottomTrailing) {
                        if let rt = store.runtimes[session.id] {
                            let style = StatusStyle.of(status: rt.status, unseen: rt.unseen, kind: session.kind)
                            if style.color != nil {
                                StatusGlyphView(glyph: style.glyph, size: 7)
                                    .frame(width: 10, height: 10)
                                    .background(Color(nsColor: .windowBackgroundColor), in: Circle())
                                    .offset(x: 2, y: 2)
                            }
                        }
                    }
            }
            if branch.activeSessions.count > 6 {
                Text("+\(branch.activeSessions.count - 6)")
                    .font(HiveFont.meta.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6)
            }
        }
        .accessibilityHidden(true)
    }
}

struct NewBranchCard: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Nueva rama", systemImage: "plus")
                .font(HiveFont.name)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: branchCardHeight)
                .hiveCard(interactive: true, dashed: true)
        }
        .buttonStyle(.plain)
        .help("Nueva rama o worktree")
    }
}
