import AppKit
import HiveCore
import SwiftUI

/// Una sesión que vive en otra computadora de la cuenta: acá se ve su historial, pero no se abre.
struct ElsewherePlaceholder: View {
    @Environment(AppStore.self) private var store
    let session: Session
    let home: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "desktopcomputer")
                    .font(HiveIcon.header)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("En «\(store.account.deviceName(for: home))»")
                        .fontWeight(.semibold)
                    Text("Esta sesión vive en esa computadora. Acá ves su historial; para usarla acá, tocá «Seguir acá».")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    // Hasta que llegue su historial, lo último que respondió.
                    if let message = session.lastMessage, !message.isEmpty,
                       !FileManager.default.fileExists(atPath: store.history.jsonlURL(session.id).path) {
                        Text(verbatim: message)
                            .lineLimit(2)
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                    FollowControls(session: session, home: home)
                        .padding(.top, 8)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            HistoryPanel(session: session)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .surfaceBackground()
    }
}

/// «Seguir acá», la espera a la otra computadora y «Seguir igual» si no responde.
struct FollowControls: View {
    @Environment(AppStore.self) private var store
    let session: Session
    let home: String

    var body: some View {
        let name = store.account.deviceName(for: home)
        switch store.following[session.id] {
        case nil:
            Button("Seguir acá") { store.followHere(session.id) }
                .buttonStyle(.borderedProminent)
                .help("La corta en «\(name)» y la trae a esta computadora, con su conversación y tus cambios sin commitear")
        case .asking:
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let quiet = store.followIsQuiet(session.id)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(quiet ? "«\(name)» no responde: puede estar apagada o sin conexión." : "Esperando a «\(name)»…")
                            .foregroundStyle(.secondary)
                    }
                    if quiet {
                        Text("Con «Seguir igual» sigue acá con la última conversación que se guardó. Lo que tenga sin commitear queda allá.")
                            .font(HiveFont.secondary)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        if quiet {
                            Button("Seguir igual") { store.followAnyway(session.id) }
                                .buttonStyle(.borderedProminent)
                        }
                        Button("Cancelar") { store.cancelFollow(session.id) }
                    }
                }
            }
        case .installing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Trayendo la sesión…")
                    .foregroundStyle(.secondary)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(message)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                }
                HStack(spacing: 8) {
                    Button("Reintentar") { store.retryFollow(session.id) }
                    if store.followCanSkipPackage(session.id) {
                        Button("Seguir igual") { store.followAnyway(session.id) }
                    }
                }
            }
        }
    }
}

/// En la barra lateral: los proyectos de la cuenta que no están en esta computadora.
struct AwayProjectsSection: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if !store.awayProjects.isEmpty {
            Section("En otras computadoras") {
                ForEach(store.awayProjects) { project in
                    AwayProjectRow(project: project)
                }
            }
        }
    }
}

struct AwayProjectRow: View {
    @Environment(AppStore.self) private var store
    let project: AwayProject
    @State private var showsActions = false

    var body: some View {
        Button {
            showsActions = true
        } label: {
            HStack(spacing: 8) {
                ProjectTile(project: Project(id: project.id, name: project.name, path: project.folder, color: project.color), size: 20)
                    .padding(2)
                    .opacity(0.6)
                VStack(alignment: .leading, spacing: 1) {
                    Text(project.name)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                    Text("No está en esta computadora")
                        .font(HiveFont.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if store.cloningAway.contains(project.id) {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showsActions, arrowEdge: .trailing) {
            AwayProjectActions(project: project) { showsActions = false }
        }
        .contextMenu { AwayProjectMenu(project: project) }
        .accessibilityLabel("\(project.name), no está en esta computadora")
    }
}

/// «Clonar», «Ya lo tengo…» y «Ocultar en esta computadora».
struct AwayProjectActions: View {
    @Environment(AppStore.self) private var store
    let project: AwayProject
    let done: () -> Void

    var body: some View {
        let cloning = store.cloningAway.contains(project.id)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(project.name)
                    .font(HiveFont.heading)
                Text(summary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if cloning {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Clonando en \(store.shortPath(project.folder))…")
                        .foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                if project.remote != nil {
                    Button {
                        Task { await store.cloneAwayProject(project.id) }
                    } label: {
                        Text("Clonar en \(store.shortPath(project.folder))")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(cloning)
                }
                Button {
                    done()
                    store.linkAwayProjectInteractive(project.id)
                } label: {
                    Text("Ya lo tengo…")
                        .frame(maxWidth: .infinity)
                }
                .disabled(cloning)
                Button {
                    done()
                    store.hideAwayProject(project.id)
                } label: {
                    Text("Ocultar en esta computadora")
                        .frame(maxWidth: .infinity)
                }
                .disabled(cloning)
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private var summary: String {
        let sessions: String? = switch project.sessions {
        case 0: nil
        case 1: String(localized: "Tiene 1 sesión.")
        default: String(localized: "Tiene \(project.sessions) sesiones.")
        }
        let place = project.remote == nil
            ? String(localized: "Está en otra de tus computadoras, sin remoto de git: elegí la carpeta donde lo tenés acá.")
            : String(localized: "Está en otra de tus computadoras. Clonalo, elegí la carpeta donde ya lo tenés u ocultalo acá.")
        return [place, sessions].compactMap { $0 }.joined(separator: " ")
    }

}

struct AwayProjectMenu: View {
    @Environment(AppStore.self) private var store
    let project: AwayProject

    var body: some View {
        if project.remote != nil {
            Button("Clonar en \(store.shortPath(project.folder))") { Task { await store.cloneAwayProject(project.id) } }
                .disabled(store.cloningAway.contains(project.id))
        }
        Button("Ya lo tengo…") { store.linkAwayProjectInteractive(project.id) }
        Divider()
        Button("Ocultar en esta computadora") { store.hideAwayProject(project.id) }
    }
}

extension AppStore {
    /// «~/Herd/tienda».
    func shortPath(_ path: String) -> String {
        ProjectSync.relative(path, home: environment.home.path)
    }

    /// «Ya lo tengo…»: elegís la carpeta donde está.
    public func linkAwayProjectInteractive(_ id: UUID) {
        guard let away = awayProjects.first(where: { $0.id == id }) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Elegir")
        panel.message = String(localized: "Elegí la carpeta donde tenés «\(away.name)» en esta computadora")
        panel.directoryURL = URL(fileURLWithPath: (away.folder as NSString).deletingLastPathComponent)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await linkAwayProject(id, at: url.path) }
    }
}
