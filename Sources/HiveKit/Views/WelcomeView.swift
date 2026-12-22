import AppKit
import HiveCore
import SwiftUI

/// Bienvenida: la primera vez, sin proyectos. Tres pasos y una zona para soltar carpetas.
struct WelcomeView: View {
    @Environment(AppStore.self) private var store
    @State private var dropTargeted = false

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 14) {
                    Image(nsImage: Self.appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 96, height: 96)
                    Text("Te damos la bienvenida a Havebee")
                        .font(HiveFont.welcome)
                    Text("Tus sesiones de Claude Code, Codex, Gemini, Grok y la terminal, ordenadas por proyecto y rama.")
                        .font(HiveFont.lead)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                VStack(alignment: .leading, spacing: 14) {
                    WelcomeStep(number: 1, title: String(localized: "Agregá tus repos"), detail: String(localized: "⌘O, podés elegir varios"))
                    WelcomeStep(number: 2, title: String(localized: "Creá una rama o worktree"), detail: String(localized: "para trabajar en paralelo sin pisarte"))
                    WelcomeStep(number: 3, title: String(localized: "Abrí Claude, Codex, Gemini, Grok o una terminal"), detail: "⌘T")
                }
                .frame(maxWidth: 420, alignment: .leading)
                dropZone
            }
            .padding(40)
            .frame(maxWidth: .infinity)
        }
    }

    private var dropZone: some View {
        VStack(spacing: 10) {
            Image(systemName: "folder.badge.plus")
                .font(HiveIcon.hero)
                .foregroundStyle(dropTargeted ? Theme.accent : .secondary)
            Text("Soltá acá las carpetas de tus repos")
                .font(HiveFont.heading)
            Button("Elegir carpetas…") { store.addProjectInteractive() }
                .buttonStyle(.hiveProminent)
                .controlSize(.large)
        }
        .padding(.vertical, 28)
        .frame(maxWidth: 520)
        .background(dropTargeted ? Theme.accentFill.opacity(0.12) : Color.primary.opacity(0.03),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(dropTargeted ? Theme.accent : Color.primary.opacity(0.22), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])))
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }.map(\.path)
            guard !folders.isEmpty else { return false }
            Task { await store.addProjects(folders) }
            return true
        } isTargeted: { dropTargeted = $0 }
        .animation(.easeOut(duration: 0.15), value: dropTargeted)
    }

    static var appIcon: NSImage {
        NSApp?.applicationIconImage ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()
    }
}

private struct WelcomeStep: View {
    let number: Int
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 12) {
            Text("\(number)")
                .font(HiveFont.body.bold())
                .fontDesign(.rounded)
                .foregroundStyle(Theme.onAccentFill)
                .frame(width: 24, height: 24)
                .background(Theme.accentFill, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(HiveFont.heading)
                Text(detail)
                    .font(HiveFont.secondary)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
