import HiveCore
import SwiftUI

/// La misma respuesta para varias sesiones. Antes de mandar se ve a cuáles va y cuáles no la pueden recibir.
struct ReplyToManySheet: View {
    @Environment(AppStore.self) private var store
    /// Las que esperaban tu turno al abrir la hoja. Una que se suma después aparece, pero sin marcar.
    @State private var chosen: Set<UUID>?

    var body: some View {
        @Bindable var replies = store.homeReplies
        let candidates = store.replyCandidates
        let ready = candidates.filter { $0.gate == .open }
        let busy = candidates.filter { $0.gate != .open }
        let chosen = chosen ?? Self.preselected(candidates)
        let targets = ready.map(\.id).filter(chosen.contains)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Responder a varias")
                    .font(HiveFont.title)
                Text("Cada una recibe el mismo texto y se pone a trabajar: gasta de tu límite.")
                    .font(HiveFont.secondary)
                    .foregroundStyle(Theme.secondaryText)
            }
            VStack(alignment: .leading, spacing: 8) {
                ReplyField(text: $replies.manyText, placeholder: String(localized: "Qué les respondés…"), label: String(localized: "Respuesta para varias sesiones"),
                           onSend: { store.sendToMany(targets) }, onCancel: { replies.showsMany = false })
                    .replyBox()
                SavedRepliesButton(text: $replies.manyText)
                    .controlSize(.small)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section(String(localized: "La pueden recibir"), note: ready.isEmpty ? String(localized: "Ninguna sesión puede recibir una respuesta ahora.") : nil) {
                        ForEach(ready) { candidate in
                            Toggle(isOn: Binding(get: { chosen.contains(candidate.id) }, set: { on in
                                self.chosen = on ? chosen.union([candidate.id]) : chosen.subtracting([candidate.id])
                            })) {
                                row(candidate, detail: candidate.failed ? String(localized: "Se cortó por un error") : nil)
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    if !busy.isEmpty {
                        section(String(localized: "Ahora no la pueden recibir")) {
                            ForEach(busy) { row($0, detail: $0.gate.reason) }
                        }
                    }
                    Text("Las sesiones que no están abiertas no aparecen.")
                        .font(HiveFont.meta)
                        .foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 400)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer()
                Button("Cancelar", role: .cancel) { replies.showsMany = false }
                    .keyboardShortcut(.cancelAction)
                    .help("Cerrar sin mandar nada (Esc). Lo que escribiste queda para la próxima.")
                Button(targets.count > 1 ? "Mandar a \(targets.count)" : "Mandar") { store.sendToMany(targets) }
                    .buttonStyle(.hiveProminent)
                    .disabled(targets.isEmpty || !HomeReplies.isMeaningful(replies.manyText))
                    .help("Mandar la respuesta a las marcadas (Enter)")
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { self.chosen = chosen }
    }

    /// Las que esperan tu turno. Las que se cortaron se pueden sumar, pero no van solas.
    static func preselected(_ candidates: [AppStore.ReplyCandidate]) -> Set<UUID> {
        Set(candidates.filter { $0.gate == .open && !$0.failed }.map(\.id))
    }

    private func section(_ title: String, note: String? = nil, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(HiveFont.heading)
            if let note {
                Text(note).font(HiveFont.secondary).foregroundStyle(Theme.secondaryText)
            }
            rows()
        }
    }

    private func row(_ candidate: AppStore.ReplyCandidate, detail: String?) -> some View {
        let item = candidate.item
        return HStack(spacing: 8) {
            AgentLogo(kind: item.session.kind, size: 14)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.session.name)
                    .font(HiveFont.body)
                    .lineLimit(1)
                Text([item.project.isScratch ? item.project.name : "\(item.project.name) › \(item.branch.name)", detail].compactMap(\.self).joined(separator: " · "))
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
