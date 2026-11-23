import AppKit
import HiveCore
import SwiftUI

/// Una sesión que vive en otra computadora de la cuenta: acá se ve, pero no se abre.
struct ElsewherePlaceholder: View {
    @Environment(AppStore.self) private var store
    let session: Session
    let home: String

    var body: some View {
        ContentUnavailableView {
            Label("En «\(store.account.deviceName(for: home))»", systemImage: "desktopcomputer")
        } description: {
            Text("Esta sesión vive en esa computadora. Acá ves su nombre y lo último que respondió, pero no se abre.")
            if let message = session.lastMessage, !message.isEmpty {
                Text(verbatim: message)
                    .lineLimit(4)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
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
                        .font(.system(size: 10.5))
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
                    .font(.headline)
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
        let sessions = switch project.sessions {
        case 0: ""
        case 1: " Tiene 1 sesión."
        default: " Tiene \(project.sessions) sesiones."
        }
        return project.remote == nil
            ? "Está en otra de tus computadoras, sin remoto de git: elegí la carpeta donde lo tenés acá." + sessions
            : "Está en otra de tus computadoras. Clonalo, elegí la carpeta donde ya lo tenés u ocultalo acá." + sessions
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
        panel.prompt = "Elegir"
        panel.message = "Elegí la carpeta donde tenés «\(away.name)» en esta computadora"
        panel.directoryURL = URL(fileURLWithPath: (away.folder as NSString).deletingLastPathComponent)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await linkAwayProject(id, at: url.path) }
    }
}
