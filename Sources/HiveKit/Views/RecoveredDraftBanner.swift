import HiveCore
import SwiftUI

/// Sigue visible después de reintentar o reabrir Hive. Copiar no lo borra ni lo manda a la IA.
struct RecoveredDraftBanner: View {
    @Environment(AppStore.self) private var store
    let sessionId: UUID
    let agent: SessionKind
    let draft: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Label("Borrador sin mandar", systemImage: "doc.text")
                    .fontWeight(.semibold)
                Spacer(minLength: 0)
                Button(copied ? "Copiado" : "Copiar borrador") {
                    ExternalApps.copyToPasteboard(draft)
                    copied = true
                }
                .help("Copiar el texto completo para pegarlo cuando la IA esté lista")
                Button("Descartar borrador", systemImage: "xmark") {
                    store.discardRecoveredDraft(sessionId)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .help("Descartar el borrador guardado")
            }
            Text(draft)
                .lineLimit(2)
                .textSelection(.enabled)
            Text("Lo guardé porque \(agent.label) no confirmó que lo recibió. Si no está en el chat, pegalo cuando esté listo.")
                .font(HiveFont.meta)
                .foregroundStyle(.secondary)
        }
        .font(HiveFont.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.info.opacity(0.1))
        // Con la terminal en un tema distinto al de la app, su fondo no dejaría leer el texto.
        .surfaceBackground()
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
        }
        .onChange(of: draft) { copied = false }
    }
}
