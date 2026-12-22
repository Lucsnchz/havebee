import AppKit
import HiveCore
import SwiftUI

/// Lo que se despliega en una tarjeta del Inicio: la última respuesta entera y dónde contestarla.
struct HomeReplyView: View {
    @Environment(AppStore.self) private var store
    let session: Session
    /// La respuesta entera; mientras se lee del historial, el resumen que guarda la sesión.
    @State private var reply: String?
    @State private var loaded = false
    /// Una vez que apareció el campo queda, aunque la sesión deje de poder recibir: ahí está lo que escribiste.
    @State private var showsField = false

    static let maxReplyHeight: CGFloat = 320

    var body: some View {
        @Bindable var replies = store.homeReplies
        let gate = store.replyGate(session.id)
        let writes = showsField || gate == .open || replies.hasDraft(session.id)
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            answer(replies)
            if writes {
                ReplyField(text: $replies.text, placeholder: String(localized: "Responder…"), label: String(localized: "Responder a \(session.name)"),
                           onSend: store.sendHomeReply, onCancel: replies.close)
                    .replyBox()
            }
            if let reason = gate.reason { hold(replies.hasDraft(session.id) ? String(localized: "\(reason). Lo que escribiste queda acá.") : "\(reason).") }
            // En una sola columna de una ventana chica, en dos renglones: los nombres van enteros.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    leadingButtons(writes: writes)
                    Spacer(minLength: 8)
                    trailingButtons(writes: writes, gate: gate)
                }
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 8) { leadingButtons(writes: writes) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) { trailingButtons(writes: writes, gate: gate) }
                }
            }
            .controlSize(.small)
        }
        .task(id: store.historyVersions[session.id] ?? 0) { await load() }
        .onAppear { showsField = writes }
        .onChange(of: writes) { if writes { showsField = true } }
        .onChange(of: replies.text) { replies.wrote() }
    }

    @ViewBuilder
    private func leadingButtons(writes: Bool) -> some View {
        @Bindable var replies = store.homeReplies
        Button("Abrir la sesión") { replies.click { SessionCard.open(session.id, in: store) } }
            .help("Ir a la terminal de esta sesión")
        if writes { SavedRepliesButton(text: $replies.text) }
    }

    @ViewBuilder
    private func trailingButtons(writes: Bool, gate: ReplyGate) -> some View {
        let replies = store.homeReplies
        Button("Cerrar") { replies.click(replies.close) }
            .help(writes ? "Volver a plegar la tarjeta (Esc). Lo que escribiste no se pierde." : "Volver a plegar la tarjeta")
        if writes {
            Button("Mandar") { replies.click(store.sendHomeReply) }
                .buttonStyle(.hiveProminent)
                .disabled(gate != .open || !HomeReplies.isMeaningful(replies.text))
                .help("Mandar la respuesta (Enter)")
        }
    }

    @ViewBuilder
    private func answer(_ replies: HomeReplies) -> some View {
        if let text = reply ?? (loaded ? nil : session.lastMessage) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(HistoryExport.blocks(text).enumerated()), id: \.offset) { _, block in
                        switch block {
                        case .prose(let text):
                            Text(HistoryMarkdown.attributed(text))
                                .font(HiveFont.body)
                                .lineSpacing(2)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        case .code(let language, let code):
                            HistoryCodeBlock(language: language, code: code)
                        }
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { replies.answerHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(replies.answerHeight, 16), Self.maxReplyHeight))
        } else {
            Text(session.lastMessage == nil ? "Todavía sin respuestas." : "Todavía no contestó lo último que le pediste.")
                .font(HiveFont.secondary)
                .foregroundStyle(Theme.secondaryText)
        }
    }

    private func hold(_ text: String) -> some View {
        Label(text, systemImage: "info.circle")
            .font(HiveFont.secondary)
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// El registro de los avisos del agente tiene cada respuesta final entera; `lastMessage` es un resumen.
    private func load() async {
        let history = store.history, id = session.id
        let log = await Task.detached(priority: .userInitiated) { history.load(id) }.value
        guard !Task.isCancelled else { return }
        reply = log.isEmpty ? session.lastMessage : HistoryExport.lastReply(log)
        loaded = true
    }
}
