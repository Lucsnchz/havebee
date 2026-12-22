import HiveCore
import Observation
import SwiftUI

/// Uso de contexto de cada sesión y límites de las cuentas de Claude y Codex. Lee los archivos cada
/// 30 segundos fuera del hilo principal (UsageReader) y lo publica para las vistas.
@Observable @MainActor
final class UsageMonitor {
    static let shared = UsageMonitor()

    /// Lo último de cada sesión de Claude o Codex.
    private(set) var sessions: [UUID: UsageSnapshot] = [:]
    /// Los límites más recientes de cada cuenta (de la sesión que informó último).
    private(set) var claude: UsageSnapshot?
    private(set) var codex: UsageSnapshot?

    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored let interval: TimeInterval

    init(interval: TimeInterval = 30) {
        self.interval = interval
    }

    /// Empieza a refrescar con los datos de este store (llamarlo varias veces no suma timers).
    func attach(_ store: AppStore) {
        guard self.store !== store || timer == nil else { return }
        self.store = store
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    func refresh() {
        guard let store, !refreshing else { return }
        var targets: [UsageTarget] = []
        for project in store.projects {
            for branch in project.branches {
                for session in branch.activeSessions where session.kind == .claude || session.kind == .codex {
                    targets.append(UsageTarget(sessionId: session.id, kind: session.kind, agentSessionId: session.agentSessionId))
                }
            }
        }
        let usageDir = store.environment.paths.usageDir
        let agents = store.environment.agents
        refreshing = true
        let frozen = targets
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { UsageMonitor.read(frozen, usageDir: usageDir, agents: agents) }.value
            self?.apply(result)
            self?.refreshing = false
        }
    }

    struct UsageTarget: Sendable {
        let sessionId: UUID
        let kind: SessionKind
        let agentSessionId: String?
    }

    nonisolated static func read(_ targets: [UsageTarget], usageDir: URL, agents: AgentStorage) -> [UUID: UsageSnapshot] {
        var result: [UUID: UsageSnapshot] = [:]
        for target in targets {
            switch target.kind {
            case .claude:
                let file = usageDir.appendingPathComponent("\(target.sessionId.uuidString).json")
                result[target.sessionId] = UsageReader.claude(usageFile: file)
            case .codex:
                guard let thread = target.agentSessionId, let rollout = agents.codexRolloutURL(thread) else { continue }
                result[target.sessionId] = UsageReader.codex(rolloutURL: rollout)
            default:
                continue
            }
        }
        return result
    }

    /// Publica lo leído (también lo usan los tests para mostrar datos fijos).
    func apply(_ snapshots: [UUID: UsageSnapshot]) {
        if sessions != snapshots { sessions = snapshots }
        let latestClaude = Self.latest(.claude, in: snapshots)
        let latestCodex = Self.latest(.codex, in: snapshots)
        if claude != latestClaude { claude = latestClaude }
        if codex != latestCodex { codex = latestCodex }
        store?.warnAboutUsage([latestClaude, latestCodex].compactMap { $0 })
    }

    /// Lo que se dice de una sesión abierta. De una cerrada no se dice nada: lo último que informó puede ser de hace días.
    /// Tampoco de una recién abierta, hasta que Claude informe de nuevo (nunca, si apagaste su uso en Ajustes). Lo de
    /// Codex sale de la misma conversación que retoma: vale desde que se abre.
    func text(for session: Session, runtime: SessionRuntime?) -> SessionUsageText? {
        guard runtime?.isRunning == true, let usage = sessions[session.id], usage.agent == session.kind else { return nil }
        if usage.agent == .claude, let launched = session.lastLaunchedAt, usage.updatedAt < launched { return nil }
        return SessionUsageText(usage)
    }

    static func latest(_ kind: SessionKind, in snapshots: [UUID: UsageSnapshot]) -> UsageSnapshot? {
        snapshots.values.filter { $0.agent == kind && !$0.limits.isEmpty }.max { $0.updatedAt < $1.updatedAt }
    }

    /// Miel y rojo desde 95 %. (El naranja es de «necesita permiso»: un «87 %» naranja en el riel
    /// parecía un pedido de permiso.)
    static func color(_ percent: Double) -> Color {
        percent >= 95 ? Theme.danger : Theme.accent
    }

    /// Desde acá el número se destaca: en miel, y en rojo desde 95 %.
    static let highPercent: Double = 80

    /// El color con el que se destaca un porcentaje: nil (va en gris) hasta 80 %, después el de la barra.
    static func highlight(_ percent: Double) -> Color? {
        percent >= highPercent ? color(percent) : nil
    }

    /// «84 %», con un espacio duro para que no se corte entre el número y el signo.
    static func percentText(_ percent: Double) -> String { String(localized: "\(Int(percent.rounded()))\u{A0}%", comment: "84 % en español, 84% en inglés") }

    /// Color del número: gris hasta 80 %, después el de la barra.
    static func textStyle(_ percent: Double) -> AnyShapeStyle {
        highlight(percent).map { AnyShapeStyle($0) } ?? AnyShapeStyle(Theme.secondaryText)
    }
}

/// Una porción de torta que empieza a las 12 y crece en el sentido de las agujas del reloj.
struct ContextPie: Shape {
    /// De 0 a 1 (lo de afuera se acota).
    var fraction: Double

    func path(in rect: CGRect) -> Path {
        let fraction = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var path = Path()
        if fraction >= 1 {
            path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        } else if fraction > 0 {
            path.move(to: center)
            path.addArc(center: center, radius: radius, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fraction),
                        clockwise: false)
            path.closeSubpath()
        }
        return path
    }
}

/// Cuánto contexto ocupa la conversación: una tortita que se llena y «72 %». En gris hasta 80 %, en
/// miel desde 80 % (con la ayuda «Conviene usar /compact») y en rojo desde 95 %. Es una torta y no un
/// arco porque el arco miel es el de «trabajando», que va justo al lado en la barra. Sin datos no
/// dibuja nada: quien lo pone en la barra lo pone solo si hay datos, para no dejar una cápsula vacía.
struct UsageBadge: View {
    @Environment(AppStore.self) private var store
    let sessionId: UUID
    var monitor: UsageMonitor = .shared

    var body: some View {
        content.task { monitor.attach(store) }
    }

    @ViewBuilder private var content: some View {
        if let percent = monitor.sessions[sessionId]?.contextPercent {
            let value = Int(percent.rounded())
            HStack(spacing: 4) {
                ZStack {
                    Circle().fill(Color.primary.opacity(0.12))
                    ContextPie(fraction: percent / 100)
                        .fill(UsageMonitor.highlight(percent) ?? Theme.secondaryText)
                }
                .frame(width: 10, height: 10)
                Text(UsageMonitor.percentText(percent))
                    .font(HiveFont.meta.weight(.medium).monospacedDigit())
                    .foregroundStyle(UsageMonitor.textStyle(percent))
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 4)
            .help(Self.helpText(percent))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(value) % del contexto ocupado")
        }
    }

    /// «72 % del contexto ocupado», y desde 80 % «… Conviene usar /compact.».
    static func helpText(_ percent: Double) -> String {
        let value = Int(percent.rounded())
        return percent >= UsageMonitor.highPercent
            ? String(localized: "\(value) % del contexto ocupado. Conviene usar /compact.")
            : String(localized: "\(value) % del contexto ocupado")
    }
}

/// «Sonnet 5.6 medio · contexto 62 % · +120 −30». El contexto se destaca desde 80 %, como en la barra de la sesión.
/// Si no entra se va el esfuerzo, que queda en la ayuda.
struct SessionUsageLine: View {
    let usage: SessionUsageText

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(line(short: false)).lineLimit(1).fixedSize()
            Text(line(short: true)).lineLimit(1)
        }
        .font(HiveFont.meta.monospacedDigit())
        .foregroundStyle(Theme.secondaryText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(usage.spoken)
    }

    private func line(short: Bool) -> AttributedString {
        let parts = usage.parts(short: short)
        var context = parts.context.map { AttributedString($0) }
        if let color = usage.contextPercent.flatMap(UsageMonitor.highlight) { context?.foregroundColor = color }
        let all = [parts.agent.map { AttributedString($0) }, context, parts.lines.map { AttributedString($0) }].compactMap(\.self)
        return all.dropFirst().reduce(all.first ?? AttributedString()) { $0 + AttributedString(" · ") + $1 }
    }
}

/// Barritas con los límites de las cuentas («Claude 5 h 23 % · semana 87 %») y, abajo, cuándo se reinicia el
/// más usado («El límite semanal se reinicia el jueves 14:00»).
/// Un clic abre las IAs instaladas y el detalle de uso. Sin porcentajes queda el acceso «IAs».
/// `compact`: para el riel angosto, un logo con el límite más usado de cada cuenta.
struct UsageSummary: View {
    @Environment(AppStore.self) private var store
    var monitor: UsageMonitor = .shared
    var now: () -> Date = Date.init
    var compact = false
    var insets = EdgeInsets()
    @State private var showsAgents = false
    @State private var hovering = false

    var body: some View {
        let date = now()
        let rows = [monitor.claude, monitor.codex].compactMap { $0 }.filter { !$0.activeLimits(now: date).isEmpty }
        Button {
            showsAgents = true
        } label: {
            VStack(alignment: compact ? .center : .leading, spacing: compact ? 8 : 7) {
                if rows.isEmpty {
                    Label(compact ? "IAs" : "IAs y uso", systemImage: "chart.bar")
                        .font(HiveFont.meta)
                        .foregroundStyle(Theme.secondaryText)
                }
                ForEach(rows, id: \.agent) { snapshot in
                    if compact {
                        UsageRailRow(snapshot: snapshot, now: date)
                    } else {
                        UsageAccountRow(snapshot: snapshot, now: date)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 26, alignment: compact ? .center : .leading)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(hovering ? 0.07 : 0),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Ver todas las IAs disponibles y sus límites de uso")
        .accessibilityLabel("IAs y límites de uso")
        .accessibilityValue(rows.map { UsageRailRow.helpText($0.agent, limits: $0.activeLimits(now: date), now: date) }
            .joined(separator: ". "))
        .popover(isPresented: $showsAgents) {
            AgentUsagePopover(monitor: monitor, now: now)
                .environment(store)
        }
        .padding(insets)
        .task { monitor.attach(store) }
    }
}

/// Todas las IAs de Hive, aunque alguna no esté instalada o todavía no informe sus límites, y al lado las
/// sesiones abiertas: debajo, el panel no entraría en la pantalla de una notebook.
struct AgentUsagePopover: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var monitor: UsageMonitor = .shared
    var now: () -> Date = Date.init

    var body: some View {
        let open = Self.openSessions(store, monitor: monitor)
        HStack(alignment: .top, spacing: 0) {
            accounts
                .padding(16)
                .frame(width: 370)
            if !open.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Sesiones abiertas")
                            .font(HiveFont.heading)
                        Text("Primero las que tienen el contexto más lleno")
                            .font(HiveFont.meta)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.horizontal, 8)
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(open) { session in
                                OpenSessionUsageRow(session: session) {
                                    dismiss()
                                    HiveNavigator.reveal(store, session: session.id)
                                }
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 460)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 16)
                .frame(width: 330)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task {
            AgentAvailability.shared(for: store).refreshIfStale()
            monitor.attach(store)
            monitor.refresh()
        }
    }

    private var accounts: some View {
        let availability = AgentAvailability.shared(for: store)
        let date = now()
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("IAs y uso")
                        .font(HiveFont.heading)
                    Text("Agentes instalados y límites de sus cuentas")
                        .font(HiveFont.meta)
                        .foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 12)
                Button {
                    availability.refresh()
                    monitor.refresh()
                } label: {
                    Label("Actualizar", systemImage: "arrow.clockwise")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Volver a consultar las IAs instaladas y sus datos de uso")
            }
            Divider()
            ForEach(SessionKind.allCases.filter(\.isAgent)) { kind in
                AgentUsageRow(kind: kind, installed: availability.checked ? availability.isInstalled(kind) : nil,
                              snapshot: UsageMonitor.latest(kind, in: monitor.sessions), now: date)
            }
        }
    }

    struct OpenSession: Identifiable {
        let item: HomeSessionGroups.Item
        let usage: SessionUsageText?
        var id: UUID { item.id }
    }

    /// Los agentes que están corriendo: primero los que tienen el contexto más lleno, después los más recientes.
    static func openSessions(_ store: AppStore, monitor: UsageMonitor) -> [OpenSession] {
        HomeSessionGroups.items(store.projects)
            .filter { $0.session.kind.isAgent && store.runtimes[$0.id]?.isRunning == true }
            .map { OpenSession(item: $0, usage: monitor.text(for: $0.session, runtime: store.runtimes[$0.id])) }
            .sorted { a, b in
                let (first, second) = (a.usage?.contextPercent ?? -1, b.usage?.contextPercent ?? -1)
                return first == second ? a.item.session.recency > b.item.session.recency : first > second
            }
    }
}

private struct OpenSessionUsageRow: View {
    let session: AgentUsagePopover.OpenSession
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let item = session.item
        let place = item.project.isScratch ? item.project.name : "\(item.project.name) › \(item.branch.name)"
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                AgentLogo(kind: item.session.kind, size: 14)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.session.name)
                        .font(HiveFont.body)
                    Text(place)
                        .font(HiveFont.meta)
                        .foregroundStyle(Theme.secondaryText)
                        .truncationMode(.middle)
                    if let usage = session.usage {
                        SessionUsageLine(usage: usage)
                    } else {
                        Text(missing).font(HiveFont.meta).foregroundStyle(Theme.secondaryText)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Abrir «\(item.session.name)»\(session.usage.map { "\n" + $0.spoken } ?? "")")
        .accessibilityLabel("\(item.session.name), \(item.session.kind.label), \(place). \(session.usage?.spoken ?? missing)")
        .accessibilityHint("Abre la sesión")
    }

    private var missing: String {
        [.claude, .codex].contains(session.item.session.kind) ? String(localized: "Sin datos todavía") : String(localized: "Havebee todavía no lee sus datos")
    }
}

private struct AgentUsageRow: View {
    let kind: SessionKind
    let installed: Bool?
    let snapshot: UsageSnapshot?
    let now: Date

    var body: some View {
        let limits = snapshot?.activeLimits(now: now) ?? []
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AgentLogo(kind: kind, size: 20)
                    .accessibilityHidden(true)
                Text(kind.label)
                    .font(HiveFont.name)
                Spacer()
                Text(installed.map { $0 ? "Instalado" : "No instalado" } ?? "Comprobando…")
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.secondaryText)
            }
            if limits.isEmpty {
                Text(kind == .claude || kind == .codex ? "Sin datos de uso recientes" : "Límites de uso aún no disponibles en Havebee")
                    .font(HiveFont.secondary)
                    .foregroundStyle(Theme.secondaryText)
            } else {
                // Claude y Codex informan dos ventanas como máximo (principal y secundaria).
                // Mantiene cada barra en su lugar cuando cambian los porcentajes.
                if let first = limits.first { limitDetail(first) }
                if limits.count > 1, let second = limits.last { limitDetail(second) }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func limitDetail(_ limit: UsageLimit) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                // Solo la primera letra: `capitalized` daba «5 Horas».
                Text(limit.longLabel.prefix(1).uppercased() + limit.longLabel.dropFirst())
                Spacer()
                Text("\(Int(limit.usedPercent.rounded())) % usado")
                    .monospacedDigit()
            }
            .font(HiveFont.secondary)
            ProgressView(value: limit.usedPercent, total: 100)
                .tint(UsageMonitor.color(limit.usedPercent))
                .accessibilityLabel("\(kind.defaultName), \(limit.longLabel)")
                .accessibilityValue("\(Int(limit.usedPercent.rounded())) % usado")
            if let reset = limit.resetsAt {
                Text(UsageReader.resetText(reset, now: now))
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
    }
}

/// En el riel: el logo de la cuenta, su límite más usado y una barrita. El detalle va en la ayuda.
struct UsageRailRow: View {
    let snapshot: UsageSnapshot
    let now: Date

    var body: some View {
        let limits = snapshot.activeLimits(now: now)
        let top = limits.max { $0.usedPercent < $1.usedPercent }
        let percent = min(max(top?.usedPercent ?? 0, 0), 100)
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                AgentLogo(kind: snapshot.agent, size: 11)
                Text(UsageMonitor.percentText(percent))
                    .font(HiveFont.meta.weight(.medium).monospacedDigit())
                    .foregroundStyle(UsageMonitor.textStyle(percent))
                    .fixedSize()
            }
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(UsageMonitor.color(percent))
                    .frame(width: max(36 * percent / 100, percent > 0 ? 2 : 0))
            }
            .frame(width: 36, height: 3)
        }
        .help(UsageRailRow.helpText(snapshot.agent, limits: limits, now: now))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(UsageRailRow.helpText(snapshot.agent, limits: limits, now: now))
    }

    /// «Claude · 5 horas: 23 % usado · semana: 41 % usado, se reinicia el jueves 14:00».
    static func helpText(_ agent: SessionKind, limits: [UsageLimit], now: Date) -> String {
        let parts = limits.map { limit in
            var text = String(localized: "\(limit.longLabel): \(Int(min(max(limit.usedPercent, 0), 100).rounded())) % usado")
            if let resets = limit.resetsAt { text += ", " + UsageReader.resetText(resets, now: now) }
            return text
        }
        return ([agent.defaultName] + parts).joined(separator: " · ")
    }
}

struct UsageAccountRow: View {
    let snapshot: UsageSnapshot
    let now: Date

    var body: some View {
        let limits = snapshot.activeLimits(now: now)
        let top = limits.max { $0.usedPercent < $1.usedPercent }
        VStack(alignment: .leading, spacing: 3) {
            // En el sidebar angosto se van primero las barritas (el porcentaje ya tiene el color) y
            // después el nombre: queda el logo.
            ViewThatFits(in: .horizontal) {
                line(limits, showName: true, showBars: true)
                line(limits, showName: true, showBars: false)
                line(limits, showName: false, showBars: false)
            }
            // El porcentaje ya está arriba: abajo solo cuándo se reinicia el límite más usado.
            if let top, top.usedPercent >= 50, let resets = top.resetsAt {
                ViewThatFits(in: .horizontal) {
                    resetText(Self.resetLine(top, resets: resets, now: now)).fixedSize()
                    resetText(Self.shortResetLine(top, resets: resets, now: now)).fixedSize()
                    // Si ni así entra, en dos líneas en vez de cortarse.
                    resetText(Self.shortResetLine(top, resets: resets, now: now))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 18)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// «El límite semanal se reinicia el domingo 21:11», «El límite de 5 horas se reinicia hoy 14:13».
    static func resetLine(_ limit: UsageLimit, resets: Date, now: Date) -> String {
        "\(windowName(limit.windowMinutes)) \(UsageReader.resetText(resets, now: now))"
    }

    /// Lo mismo, más corto, para el sidebar angosto: «Semana: se reinicia el domingo 21:11».
    static func shortResetLine(_ limit: UsageLimit, resets: Date, now: Date) -> String {
        let name = limit.longLabel.prefix(1).uppercased() + limit.longLabel.dropFirst()
        return "\(name): \(UsageReader.resetText(resets, now: now))"
    }

    private func resetText(_ text: String) -> some View {
        Text(text)
            .font(HiveFont.meta)
            .foregroundStyle(Theme.secondaryText)
    }

    /// El nombre de un límite según su ventana: «El límite semanal», «El límite de 5 horas»… Sin
    /// ventana conocida (Codex no siempre la manda), «El límite». Antes era «La semanal», sin decir de qué.
    static func windowName(_ minutes: Int?) -> String { String(localized: "El \(limitName(minutes))", comment: "El límite de 5 horas") }

    /// Lo mismo, para el medio de una oración: «límite de 5 horas».
    static func limitName(_ minutes: Int?) -> String {
        switch minutes {
        case 10080?: String(localized: "límite semanal")
        case 1440?: String(localized: "límite diario")
        case 60?: String(localized: "límite de una hora")
        case 1?: String(localized: "límite de un minuto")
        case let minutes? where minutes > 0 && minutes % 1440 == 0: String(localized: "límite de \(minutes / 1440) días")
        case let minutes? where minutes > 60 && minutes % 60 == 0: String(localized: "límite de \(minutes / 60) horas")
        case let minutes? where minutes > 0: String(localized: "límite de \(minutes) minutos")
        default: String(localized: "límite")
        }
    }

    private func line(_ limits: [UsageLimit], showName: Bool, showBars: Bool) -> some View {
        HStack(spacing: 6) {
            AgentLogo(kind: snapshot.agent, size: 12)
                .help(snapshot.agent.label)
            if showName {
                Text(snapshot.agent.defaultName)
                    .font(HiveFont.meta.weight(.semibold))
                    .fixedSize()
            }
            Spacer(minLength: 2)
            ForEach(Array(limits.enumerated()), id: \.offset) { _, limit in
                UsageLimitBar(agent: snapshot.agent, limit: limit, now: now, showsBar: showBars)
            }
        }
    }
}

private struct UsageLimitBar: View {
    let agent: SessionKind
    let limit: UsageLimit
    let now: Date
    var showsBar = true

    var body: some View {
        let percent = min(max(limit.usedPercent, 0), 100)
        HStack(spacing: 3) {
            Text(limit.label)
                .font(HiveFont.meta)
                .foregroundStyle(.secondary)
                .fixedSize()
            if showsBar {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(UsageMonitor.color(percent))
                        .frame(width: max(22 * percent / 100, percent > 0 ? 2 : 0))
                }
                .frame(width: 22, height: 4)
            }
            Text(UsageMonitor.percentText(percent))
                .font(HiveFont.meta.weight(.medium).monospacedDigit())
                .foregroundStyle(UsageMonitor.textStyle(percent))
                .fixedSize()
        }
        .help(helpText(percent))
        .accessibilityLabel(helpText(percent))
    }

    private func helpText(_ percent: Double) -> String {
        var text = String(localized: "\(agent.defaultName) · \(limit.longLabel): \(Int(percent.rounded())) % usado")
        if let resets = limit.resetsAt { text += " · " + UsageReader.resetText(resets, now: now) }
        return text
    }
}
