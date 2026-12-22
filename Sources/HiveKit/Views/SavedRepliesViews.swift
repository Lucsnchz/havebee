import HiveCore
import SwiftUI

/// «Guardadas», al lado del campo: elegir una la escribe ahí, sin mandarla.
struct SavedRepliesButton: View {
    @Binding var text: String
    @State private var shows = false

    var body: some View {
        Button("Guardadas") { shows.toggle() }
            .help("Usar o guardar una respuesta que escribís seguido")
            .popover(isPresented: $shows, arrowEdge: .bottom) {
                SavedRepliesList(text: $text) { shows = false }
            }
    }
}

struct SavedRepliesList: View {
    @Environment(AppStore.self) private var store
    @Binding var text: String
    let onPick: () -> Void

    var body: some View {
        let replies = store.homeReplies
        VStack(alignment: .leading, spacing: 8) {
            Text("Respuestas guardadas")
                .font(HiveFont.heading)
                .padding(.horizontal, 8)
            if replies.saved.items.isEmpty {
                Text("No tenés ninguna. Escribí una respuesta y guardala desde acá.")
                    .font(HiveFont.secondary)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(replies.saved.items, id: \.self) { reply in
                            SavedReplyRow(reply: reply) {
                                text = SavedReplies.insert(reply, into: text)
                                onPick()
                            } onDelete: {
                                replies.saved.remove(reply)
                            }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 280)
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Button("Guardar lo que escribiste") { replies.saved.add(text) }
                .controlSize(.small)
                .disabled(!replies.saved.canAdd(text))
                .help(replies.saved.canAdd(text) ? "Suma lo que está en el campo a esta lista" : "Escribí una respuesta que todavía no esté en la lista")
                .padding(.horizontal, 8)
        }
        .padding(12)
        .frame(width: 360)
    }
}

private struct SavedReplyRow: View {
    let reply: String
    let onPick: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onPick) {
                Text(reply)
                    .font(HiveFont.body)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Escribirla en el campo, sin mandarla")
            Button("Borrar", action: onDelete)
                .buttonStyle(.plain)
                .font(HiveFont.meta)
                .foregroundStyle(Theme.secondaryText)
                .help("Sacarla de la lista")
                .accessibilityLabel("Borrar: \(reply)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onHover { hovering = $0 }
    }
}
