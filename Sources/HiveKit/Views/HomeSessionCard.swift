import HiveCore
import SwiftUI

/// Tarjeta del Inicio: de qué proyecto es, qué pasó o qué está haciendo, y hace cuánto. El estado ya lo dice
/// el título de su grupo, así que acá pesa distinto en lugar de repetirse: con fondo y borde de color si
/// necesita permiso o se cortó, con un punto verde si te espera y no la viste, y gris lo demás.
/// Tocarla abre la sesión; «Responder» la despliega con la respuesta entera (ver `HomeReplyView`).
struct HomeSessionCard: View {
    @Environment(AppStore.self) private var store
    @Environment(\.hiveNow) private var fixedNow
    let project: Project
    let branch: Branch
    let session: Session
    var monitor: UsageMonitor = .shared
    /// Cambió de estado mientras el Inicio está quieto (ver `HomeSessionGroups.Places`): el título de su grupo
    /// ya no vale para ella, así que lo dice la tarjeta.
    var changedState = false
    @State private var hovering = false

    var body: some View {
        let rt = store.runtimes[session.id]
        let style = StatusStyle.of(status: rt?.status ?? .dormant, unseen: rt?.unseen ?? false, kind: session.kind,
                                   background: (rt?.backgroundAgents ?? 0) > 0)
        // El mismo nombre que su pestaña: una Terminal dice qué está corriendo.
        let name = SessionTitle.shown(session, running: rt?.runningCommand)
        let place = project.isScratch ? project.name : "\(project.name) › \(branch.name)"
        let replies = store.homeReplies
        let expanded = replies.openId == session.id
        // Con una respuesta desplegada ninguna tarjeta cambia de alto: se te correría el campo donde escribís.
        let offer = rt?.permissionOffer
        let permission = replies.openId == nil ? offer : nil
        let summary = permission.map { SessionCard.Summary(text: $0.details.title, isNotice: true) } ?? (session.wasInterrupted(status: rt?.status)
            ? SessionCard.Summary(text: store.interruptedState(session, branch: branch, project: project).text, isNotice: true)
            : SessionCard.summary(session: session, branchName: branch.name, runtime: rt))
        let usage = monitor.text(for: session, runtime: rt)
        let action = expanded ? nil : offer != nil && permission == nil ? .decide
            : HomeCardAction.of(gate: store.replyGate(session.id), hasReply: session.lastMessage?.isEmpty == false, hasDraft: replies.hasDraft(session.id))
        // Abrir la sesión es un botón debajo de todo, no la tarjeta: dentro de un botón no puede haber otro ni
        // un campo donde escribir. Lo que solo se lee deja pasar los clics.
        let open = Button { replies.click { SessionCard.open(session.id, in: store) } } label: { Color.clear }
            .buttonStyle(HomeCardOpenStyle())
            .accessibilityLabel("\(name), \(session.kind.label), \(style.text). \(summary.text) \(place)\(usage.map { ". " + $0.spoken } ?? "")")
            .accessibilityHint("Abre la sesión")
            // «Leer» aparece con el puntero: VoiceOver no lo encontraría, así que lo tiene entre las acciones de la tarjeta.
            .accessibilityActions {
                if let action, !action.isAlwaysShown { Button(action.title) { perform(action) } }
            }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                ProjectTile(project: project, size: 30)
                    .overlay(alignment: .bottomTrailing) { agentBadge }
                    .justForReading()
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if changedState || Self.marks(style.glyph) { StatusGlyphView(glyph: style.glyph, size: 10) }
                        Text(name)
                            .font(HiveFont.name)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        time(rt).font(HiveFont.meta).fixedSize()
                    }
                    .justForReading()
                    // Desplegada, la respuesta va entera más abajo.
                    if !expanded || summary.isNotice {
                        Text(summary.text)
                            .font(HiveFont.secondary)
                            .foregroundStyle(summary.failed ? Theme.danger : SessionCard.alertColor(style) == nil ? Theme.secondaryText : .primary)
                            // Lo que pide tiene que leerse sin entrar.
                            .lineLimit(summary.isNotice ? 3 : 1)
                            .multilineTextAlignment(.leading)
                            .justForReading()
                    }
                    HStack(spacing: 8) {
                        Text(place)
                            .font(HiveFont.meta)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .justForReading()
                        Spacer(minLength: 0)
                        if let action {
                            HomeReplyButton(action: action) { perform(action) }
                                .accessibilityLabel("\(action.title): \(name)")
                                .opacity(action.isAlwaysShown || hovering ? 1 : 0)
                        }
                    }
                    // El mismo alto con o sin botón, para que los renglones de una fila queden parejos.
                    .frame(minHeight: 18)
                    if let usage { SessionUsageLine(usage: usage).justForReading() }
                    ReviewLine(review: store.reviews[session.id]).justForReading()
                }
            }
            .background { if expanded { open } }
            if let permission {
                HomePermissionView(session: session, offer: permission, count: rt?.permissionCount ?? 1).id(permission.id)
            } else if offer == nil, let note = rt?.permissionNote, note.key == rt?.pendingPermission {
                Label(note.reason.text, systemImage: "info.circle")
                    .font(HiveFont.secondary)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .justForReading()
            }
            if expanded { HomeReplyView(session: session) }
        }
        .padding(12)
        // Todas las de una fila, del alto de la más alta.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            if expanded {
                Color.clear.onGeometryChange(for: HomeReplies.Fit.self) { proxy in
                    let visible = proxy.bounds(of: .scrollView)?.maxY ?? proxy.size.height
                    return HomeReplies.Fit(height: proxy.size.height, hidden: max(0, proxy.size.height - visible))
                } action: { replies.fits($0) }
            } else {
                open
            }
        }
        .hiveCard(interactive: !expanded, tint: SessionCard.alertColor(style))
        .onHover { hovering = $0 }
        .contextMenu { SessionMenu(project: project, branch: branch, session: session) }
        .help(expanded ? "" : "\(name) · \(style.text)\n\(session.kind.label) en \(place)\(usage.map { "\n" + $0.spoken } ?? "")")
    }

    private func perform(_ action: HomeCardAction) {
        let replies = store.homeReplies
        replies.click { if action == .decide { replies.close() } else { store.openHomeReply(session.id) } }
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
        } else if let date = rt?.news?.date ?? session.lastActivityAt ?? session.lastLaunchedAt {
            Text(RelativeTime.string(date, relativeTo: fixedNow ?? Date(), short: true))
                .foregroundStyle(Theme.secondaryText)
        }
    }
}

/// Lo que ofrece la tarjeta además de abrir la sesión.
enum HomeCardAction: Equatable {
    case reply
    /// Dejaste una respuesta por la mitad.
    case resume
    /// No se le puede contestar, pero su respuesta se puede leer sin abrirla.
    case read
    /// Pide un permiso que se contesta desde acá, pero hay una respuesta desplegada en otra tarjeta.
    case decide

    static func of(gate: ReplyGate, hasReply: Bool, hasDraft: Bool) -> HomeCardAction? {
        if hasDraft { return .resume }
        return switch gate {
        case .open: .reply
        case .closed, .starting, .unsent, .unsure: hasReply ? .read : nil
        // Lo último que respondió es de otro pedido.
        case .permission, .paused, .working: nil
        }
    }

    var title: String {
        switch self {
        case .reply: String(localized: "Responder")
        case .resume: String(localized: "Seguir escribiendo")
        case .read: String(localized: "Leer")
        case .decide: String(localized: "Ver el pedido")
        }
    }

    var help: String {
        switch self {
        case .reply, .resume: String(localized: "Leer la respuesta entera y contestar sin salir del Inicio")
        case .read: String(localized: "Leer la última respuesta entera sin abrir la sesión")
        case .decide: String(localized: "Plegar la respuesta que tenés abierta (no se pierde) y ver este permiso para contestarlo")
        }
    }

    /// Las que te esperan lo muestran siempre; en las demás aparece al pasar el puntero.
    var isAlwaysShown: Bool { self != .read }
}

private struct HomeCardOpenStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Color.primary.opacity(configuration.isPressed ? 0.06 : 0)
            .contentShape(Rectangle())
            .clipShape(RoundedRectangle(cornerRadius: HiveCard.cardRadius, style: .continuous))
    }
}

/// «Responder», chico y con su nombre, en el renglón del proyecto.
private struct HomeReplyButton: View {
    let action: HomeCardAction
    let perform: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: perform) {
            Text(action.title)
                .font(HiveFont.meta.weight(.medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(hovering ? 0.16 : 0.08), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(action.help)
    }
}

private extension View {
    /// Los clics pasan de largo y VoiceOver no lo repite: ya lo dice el botón que abre la sesión.
    func justForReading() -> some View { allowsHitTesting(false).accessibilityHidden(true) }
}
