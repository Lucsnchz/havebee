import HiveCore
import SwiftUI

/// Tarjeta del Inicio: de qué proyecto es, qué pasó o qué está haciendo, y hace cuánto. El estado ya lo dice
/// el título de su grupo, así que acá pesa distinto en lugar de repetirse: con fondo y borde de color si
/// necesita permiso o se cortó, con un punto verde si te espera y no la viste, y gris lo demás.
struct HomeSessionCard: View {
    @Environment(AppStore.self) private var store
    @Environment(\.hiveNow) private var fixedNow
    let project: Project
    let branch: Branch
    let session: Session

    var body: some View {
        let rt = store.runtimes[session.id]
        let style = StatusStyle.of(status: rt?.status ?? .dormant, unseen: rt?.unseen ?? false, kind: session.kind,
                                   background: (rt?.backgroundAgents ?? 0) > 0)
        let summary = session.wasInterrupted(status: rt?.status)
            ? SessionCard.Summary(text: store.interruptedState(session, branch: branch, project: project).text, isNotice: true)
            : SessionCard.summary(session: session, branchName: branch.name, runtime: rt)
        let place = project.isScratch ? project.name : "\(project.name) › \(branch.name)"
        Button {
            SessionCard.open(session.id, in: store)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                ProjectTile(project: project, size: 30)
                    .overlay(alignment: .bottomTrailing) { agentBadge }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if Self.marks(style.glyph) { StatusGlyphView(glyph: style.glyph, size: 10) }
                        Text(session.name)
                            .font(HiveFont.heading)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        time(rt).font(HiveFont.meta).fixedSize()
                    }
                    Text(summary.text)
                        .font(HiveFont.secondary)
                        .foregroundStyle(SessionCard.alertColor(style) == nil ? Theme.secondaryText : .primary)
                        // Lo que pide tiene que leerse sin entrar.
                        .lineLimit(summary.isNotice ? 3 : 1)
                        .multilineTextAlignment(.leading)
                    Text(place)
                        .font(HiveFont.meta)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(12)
            // Todas las de una fila, del alto de la más alta.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .hiveCard(interactive: true, tint: SessionCard.alertColor(style))
        }
        .buttonStyle(.plain)
        .contextMenu { SessionMenu(project: project, branch: branch, session: session) }
        .help("\(session.name) · \(style.text)\n\(session.kind.label) en \(place)")
        .accessibilityLabel("\(session.name), \(session.kind.label), \(style.text). \(summary.text) \(place)")
        .accessibilityHint("Abre la sesión")
    }

    /// Los estados que te esperan llevan su marca también en la tarjeta; de los demás alcanza con el título del grupo.
    static func marks(_ glyph: StatusGlyph) -> Bool { [.attention, .failed, .pending].contains(glyph) }

    /// Qué IA es, en la esquina del ícono del proyecto.
    private var agentBadge: some View {
        AgentLogo(kind: session.kind, size: 12)
            .padding(2)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .offset(x: 6, y: 6)
    }

    /// Hace cuánto que trabaja, o cuándo se usó por última vez (nada si nunca se abrió).
    @ViewBuilder
    private func time(_ rt: SessionRuntime?) -> some View {
        if rt?.status == .working, let since = rt?.workingSince {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(RelativeTime.elapsed((fixedNow ?? context.date).timeIntervalSince(since)))
                    .monospacedDigit()
                    .foregroundStyle(Theme.accent)
            }
        } else if let date = session.lastActivityAt ?? session.lastLaunchedAt {
            Text(RelativeTime.string(date, relativeTo: fixedNow ?? Date(), short: true))
                .foregroundStyle(Theme.secondaryText)
        }
    }
}
