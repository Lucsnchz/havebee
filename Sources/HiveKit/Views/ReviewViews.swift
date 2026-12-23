import HiveCore
import SwiftUI

/// En el Resumen de un proyecto: si otra IA revisa cuando una termina.
struct ReviewSection: View {
    @Environment(AppStore.self) private var store
    let project: Project
    @State private var untrusted: [FolderTrustNotice.Pair] = []

    var body: some View {
        let availability = AgentAvailability.shared(for: store)
        let ready = availability.isInstalled(.claude) && availability.isInstalled(.codex)
        Toggle(isOn: Binding(get: { project.reviews && ready }, set: { store.setReviews($0, project: project.id) })) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Que otra IA revise al terminar").font(HiveFont.body)
                Text(ready
                    ? "Cuando una termina un pedido y cambió archivos, la otra los lee sin poder tocarlos y le manda lo que encontró, una sola vez. Codex revisa a Claude y Claude a Codex. Gasta del límite de las dos."
                    : "Hacen falta Claude y Codex instalados.")
                    .font(HiveFont.secondary)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if ready, project.reviews, !untrusted.isEmpty { FolderTrustNotice(pairs: untrusted) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .disabled(!ready)
        .padding(14)
        .hiveCard()
        .findsUntrusted([.init(kind: .claude, project: project.id), .init(kind: .codex, project: project.id)], store: store, into: $untrusted)
        .onAppear { availability.refreshIfStale() }
    }
}

/// Debajo de la terminal: cómo va la revisión de esta sesión, y qué se puede hacer con lo que encontró.
struct ReviewBar: View {
    @Environment(AppStore.self) private var store
    let sessionId: UUID
    let kind: SessionKind

    var body: some View {
        if let review = store.reviews[sessionId], let text = review.text {
            HStack(spacing: 10) {
                if review.isActive {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: review.symbol)
                        .foregroundStyle(review.result?.ending == .failed ? Theme.danger : Theme.accent)
                        .accessibilityHidden(true)
                }
                Text(text).lineLimit(2)
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    if let reader = review.readerId, store.sessionContext(reader)?.session.isArchived == false {
                        Button("Ver la revisión") { HiveNavigator.reveal(store, session: reader) }
                    }
                    if review.result?.ending == .yours {
                        Button("Mandársela a \(kind.defaultName)") { store.sendReview(sessionId) }
                            .help("Le llega marcada como una revisión, no como si la hubieras escrito vos")
                    }
                    if !review.isActive {
                        Button("Cerrar", systemImage: "xmark") { store.dismissReview(sessionId) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                    }
                }
                .controlSize(.small)
                .fixedSize()
            }
            .font(HiveFont.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Theme.info.opacity(0.1))
            .surfaceBackground()
        }
    }
}

/// En una tarjeta: la revisión en una línea.
struct ReviewLine: View {
    let review: Review?

    var body: some View {
        if let review, let text = review.text {
            Label(text, systemImage: review.symbol)
                .font(HiveFont.meta)
                .foregroundStyle(review.result?.ending == .yours ? Color.primary : Theme.secondaryText)
                .lineLimit(1)
                .help(text)
        }
    }
}

extension Review {
    var symbol: String {
        switch result?.ending {
        case nil: "eyeglasses"
        case .clean, .handled: "checkmark.seal"
        case .yours: "exclamationmark.bubble"
        case .failed: "xmark.seal"
        }
    }
}
