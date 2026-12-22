import AppKit
import HiveCore
import Observation
import SwiftUI

/// Pedido para que el panel de historial de una sesión muestre una búsqueda y salte a una entrada
/// (lo deja ⌘K con «?» antes de abrir la sesión).
@Observable @MainActor
final class HistoryJumpRequest {
    struct Jump: Equatable {
        let sessionId: UUID
        let entryId: UUID
        let query: String
    }

    static let shared = HistoryJumpRequest()
    var pending: Jump?
}

/// Panel lateral con todo lo que se habló en la sesión, también lo anterior a cada /clear.
/// «Todo» muestra la conversación completa (la copia de Hive de los transcripts más el transcript
/// vivo); «Solo respuestas finales», lo que avisaron los hooks: tu pedido y la respuesta de cada turno.
struct HistoryPanel: View {
    @Environment(AppStore.self) private var store
    let session: Session
    /// El botón que busca en todas las sesiones abre ⌘K. Dentro de una hoja (una archivada, o el propio
    /// ⌘K) no se ofrece: no se puede abrir otra hoja encima.
    var showsGlobalSearch = true
    @AppStorage("historyShowEverything") private var showEverything = true
    @State private var everything: [HistoryEntry] = []
    @State private var finals: [HistoryEntry] = []
    @State private var loaded = false
    @State private var query = ""
    @State private var matchIndex = 0
    @State private var note: String?
    /// Los pedidos de lo que se está mostrando.
    @State private var prompts = PromptList([])
    @State private var scrollTarget: ScrollTarget?
    /// Entrada a la que hay que saltar cuando se aplique la búsqueda (viene de ⌘K con «?»).
    @State private var jumpTarget: UUID?
    @FocusState private var searchFocused: Bool
    @State private var scroll = HistoryScroll()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Una entrada a la que ir. Cada pedido es distinto: elegir dos veces la misma vuelve a llevarte.
    private struct ScrollTarget: Equatable {
        let entry: UUID
        let request = UUID()
    }

    private var reportsConversation: Bool { session.kind.reportsConversation }
    private var entries: [HistoryEntry] { showEverything && reportsConversation ? everything : finals }
    private var matches: [UUID] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return entries.filter { $0.role != .marker && HistoryExport.matches($0.text, query: q) }.map(\.id)
    }
    private var currentMatch: UUID? { matches.isEmpty ? nil : matches[min(matchIndex, matches.count - 1)] }

    var body: some View {
        let shown = entries
        let found = matches
        VStack(spacing: 0) {
            header(shown)
            if reportsConversation && (!shown.isEmpty || !query.isEmpty) {
                controls(found)
            }
            Divider()
            if shown.isEmpty {
                emptyState
            } else {
                timeline(shown, found: found)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .surfaceBackground()
        .task(id: reloadKey) { await keepLoaded() }
        .onChange(of: query) { focusMatch() }
        .onChange(of: HistoryJumpRequest.shared.pending?.entryId) { applyJumpIfNeeded() }
        .onChange(of: session.id) { scroll.goToEnd() }
        .onChange(of: shown) { prompts = PromptList(shown) }
    }

    // MARK: - Partes

    private func header(_ shown: [HistoryEntry]) -> some View {
        // En el ancho mínimo del panel, el ícono le deja su lugar a «Tus pedidos».
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(.secondary)
                headerContent(shown)
            }
            HStack(spacing: 6) { headerContent(shown) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    @ViewBuilder private func headerContent(_ shown: [HistoryEntry]) -> some View {
        // El aviso («Copiado») va en el lugar del título: al lado de «Tus pedidos» no entraban los dos.
        Text(note ?? String(localized: "Historial"))
            .font(HiveFont.heading)
            .fixedSize()
            .contentTransition(.opacity)
        Spacer(minLength: 0)
        if reportsConversation {
            HistoryPromptsMenu(prompts: prompts) { scrollTarget = ScrollTarget(entry: $0) }
        }
        if showsGlobalSearch {
            // Una sola búsqueda en todas las sesiones: la de ⌘K con «?», con lo que ya escribiste acá.
            // Otro ícono que la lupa del campo, que busca solo en esta sesión.
            HistoryIconButton(symbol: "bubble.left.and.text.bubble.right", label: String(localized: "Buscar en todas las sesiones (⌘K con «?»)")) {
                store.openSwitcher(query: SwitcherIndex.historySearch(query))
            }
        }
        HistoryIconButton(symbol: "doc.on.doc", label: String(localized: "Copiar todo el historial")) {
            ExternalApps.copyToPasteboard(HistoryExport.plainText(shown, agent: session.kind.label))
            flash(String(localized: "Copiado"))
        }
        .disabled(shown.isEmpty)
        HistoryIconButton(symbol: "arrow.up.forward.square", label: String(localized: "Abrir el archivo (es el mismo que puede leer la IA)")) {
            NSWorkspace.shared.open(store.history.markdownURL(session.id))
        }
        .disabled(shown.isEmpty)
    }

    private func controls(_ found: [UUID]) -> some View {
        VStack(spacing: 8) {
            // Al cambiar la lista entera se empieza por lo último.
            Picker("Qué mostrar", selection: Binding(get: { showEverything }, set: { scroll.goToEnd(); showEverything = $0 })) {
                Text("Todo").tag(true)
                Text("Solo respuestas finales").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("«Todo» incluye lo que la IA fue contando mientras trabajaba; «Solo respuestas finales», tu pedido y la respuesta de cada turno.")

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(HiveFont.secondary)
                    .foregroundStyle(.secondary)
                TextField("Buscar en el historial", text: $query)
                    .textFieldStyle(.plain)
                    .font(HiveFont.body)
                    .focused($searchFocused)
                    .onSubmit { step(+1) }
                    .onExitCommand { query = "" }
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(found.isEmpty ? "Sin resultados" : "\(min(matchIndex, found.count - 1) + 1) de \(found.count)")
                        .font(HiveFont.meta.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    HistoryIconButton(symbol: "chevron.up", label: String(localized: "Coincidencia anterior")) { step(-1) }
                        .disabled(found.isEmpty)
                    HistoryIconButton(symbol: "chevron.down", label: String(localized: "Coincidencia siguiente")) { step(+1) }
                        .disabled(found.isEmpty)
                    HistoryIconButton(symbol: "xmark.circle.fill", label: String(localized: "Borrar la búsqueda")) { query = "" }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private func timeline(_ shown: [HistoryEntry], found: [UUID]) -> some View {
        let items = HistoryTimelineItem.build(shown)
        let matchSet = Set(found)
        // Una sola vez: `currentMatch` vuelve a buscar en todas las entradas y acá se usa en cada fila.
        let current = found.isEmpty ? nil : found[min(matchIndex, found.count - 1)]
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(items) { item in
                        switch item {
                        case .day(let label, _):
                            HistoryDaySeparator(label: label)
                        case .entry(let entry):
                            HistoryRow(entry: entry, agent: entry.agent ?? session.kind, query: matchSet.contains(entry.id) ? query : "",
                                       isCurrentMatch: entry.id == current)
                                .id(entry.id)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
                .background(HistoryScrollReader(scroll: scroll))
            }
            .overlay(alignment: .bottom) {
                if scroll.newMessages > 0 {
                    HistoryNewMessagesButton(count: scroll.newMessages) { scroll.goToEnd() }
                        .padding(.bottom, 12)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: scroll.newMessages > 0)
            .onAppear { scroll.show(shown, following: query.isEmpty) }
            .onChange(of: shown.last?.id) { scroll.show(shown, following: query.isEmpty) }
            .onChange(of: scrollTarget) {
                guard let target = scrollTarget else { return }
                scroll.stay()
                // Sin animación: con filas todavía sin medir en el medio, animado quedaba en otro lado.
                proxy.scrollTo(target.entry, anchor: .center)
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        VStack(spacing: 12) {
            if !loaded && reportsConversation {
                ProgressView().controlSize(.small)
            } else {
                Text(Self.emptyText(session.kind))
                    .font(HiveFont.secondary)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if !reportsConversation {
                    let terminal = store.runtimes[session.id]?.terminal
                    Button {
                        guard let text = terminal?.fullText() else { return }
                        ExternalApps.copyToPasteboard(text)
                        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
                        flash(lines == 1 ? String(localized: "Copiado (1 línea)") : String(localized: "Copiado (\(lines) líneas)"))
                    } label: {
                        Label("Copiar el scroll de la terminal", systemImage: "doc.on.doc")
                    }
                    .disabled(terminal == nil)
                    .help(terminal == nil ? "La terminal no está abierta" : "Copia todo el texto de la terminal, con el scroll incluido")
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func emptyText(_ kind: SessionKind) -> String {
        switch kind {
        case .claude, .codex:
            String(localized: "Todavía no hay mensajes. Lo que hables con \(kind.label) se guarda acá, también lo anterior a cada /clear.")
        case .gemini:
            String(localized: "Gemini no avisa sus mensajes a Havebee, así que no hay historial acá. Todo queda en el scroll de la terminal.")
        case .grok:
            String(localized: "Todavía no hay mensajes. De Grok se guardan tus pedidos y sus respuestas finales; el resto queda en el scroll de la terminal.")
        case .shell:
            String(localized: "Las terminales no tienen historial de chat. Todo queda en el scroll de la terminal.")
        }
    }

    // MARK: - Carga

    private var reloadKey: String {
        "\(session.id)-\(session.kind.rawValue)-\(store.historyVersions[session.id] ?? 0)-\(session.agentSessionId ?? "")"
    }

    /// Carga en segundo plano y, mientras el agente trabaja, vuelve a leer su transcript cada tanto
    /// (la caché por fecha de modificación hace que no cueste nada si no cambió).
    private func keepLoaded() async {
        await reload()
        applyJumpIfNeeded()
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            if store.runtimes[session.id]?.status == .working { await reload() }
        }
    }

    private func reload() async {
        let id = session.id
        let kind = session.kind
        let agentId = session.agentSessionId
        let history = store.history
        let agents = store.environment.agents
        let result = await Task.detached(priority: .userInitiated) { () -> (finals: [HistoryEntry], everything: [HistoryEntry]) in
            let log = history.load(id)
            guard kind.reportsConversation else { return (log, log) }
            var live: [URL] = []
            if let agentId, let current = agents.transcriptURL(agentId, agent: kind),
               !live.contains(where: { $0.standardizedFileURL == current.standardizedFileURL }) {
                live.append(current)
            }
            live = live.filter { FileManager.default.fileExists(atPath: $0.path) }
            return (log, history.fullTimeline(id, agent: kind, live: live))
        }.value
        guard !Task.isCancelled else { return }
        if finals != result.finals { finals = result.finals }
        if everything != result.everything { everything = result.everything }
        loaded = true
    }

    // MARK: - Búsqueda

    private func step(_ delta: Int) {
        let count = matches.count
        guard count > 0 else { return }
        matchIndex = (min(matchIndex, count - 1) + delta + count) % count
        scrollToMatch()
    }

    private func scrollToMatch() {
        scrollTarget = currentMatch.map { ScrollTarget(entry: $0) }
    }

    /// Con una búsqueda nueva va a la primera coincidencia (o a la entrada pedida, si viene de un salto).
    private func focusMatch() {
        let found = matches
        if let target = jumpTarget {
            jumpTarget = nil
            // En «Todo», el mensaje del registro puede verse como su copia del transcript (otro ID).
            let foundSet = Set(found)
            let candidates = entries.filter { foundSet.contains($0.id) }
            let original = finals.first { $0.id == target } ?? everything.first { $0.id == target }
            if let resolved = original.flatMap({ HistoryExport.counterpart(of: $0, in: candidates) }),
               let index = found.firstIndex(of: resolved) {
                matchIndex = index
                scrollTarget = ScrollTarget(entry: resolved)
                return
            }
        }
        matchIndex = 0
        scrollToMatch()
    }

    /// Si se llegó desde ⌘K con «?», muestra la búsqueda y salta a esa entrada.
    private func applyJumpIfNeeded() {
        guard let jump = HistoryJumpRequest.shared.pending, jump.sessionId == session.id, loaded else { return }
        HistoryJumpRequest.shared.pending = nil
        if reportsConversation && !finals.contains(where: { $0.id == jump.entryId }) { showEverything = true }
        jumpTarget = jump.entryId
        if query == jump.query { focusMatch() } else { query = jump.query }
    }

    private func flash(_ text: String) {
        withAnimation { note = text }
        Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            withAnimation { if note == text { note = nil } }
        }
    }
}

/// «Tus pedidos»: una línea y la hora de cada uno, para volver a ese momento de la charla.
struct HistoryPromptsMenu: View {
    let prompts: PromptList
    let open: (UUID) -> Void

    var body: some View {
        Menu("Tus pedidos") { HistoryPromptItems(prompts: prompts, open: open) }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(prompts.days.isEmpty)
            .help("Ir a uno de tus pedidos")
    }
}

struct HistoryPromptItems: View {
    let prompts: PromptList
    let open: (UUID) -> Void

    var body: some View {
        ForEach(prompts.days) { day in
            Section(day.label) {
                ForEach(day.prompts) { prompt in
                    Button("\(prompt.date.formatted(date: .omitted, time: .shortened))  \(prompt.line)") { open(prompt.id) }
                }
            }
        }
    }
}

/// «↓ 2 mensajes nuevos», sobre el final de la lista mientras leés más arriba.
struct HistoryNewMessagesButton: View {
    let count: Int
    let action: () -> Void

    static func text(_ count: Int) -> String { count == 1 ? String(localized: "1 mensaje nuevo") : String(localized: "\(count) mensajes nuevos") }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down")
                    .foregroundStyle(Theme.accent)
                Text(Self.text(count))
                    .monospacedDigit()
            }
            .font(HiveFont.secondary.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .hiveFloating()
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Ir al último mensaje")
        .accessibilityLabel("\(Self.text(count)). Ir al último")
    }
}

/// Un elemento de la línea de tiempo: un separador de día o una entrada.
enum HistoryTimelineItem: Identifiable {
    case day(String, Date)
    case entry(HistoryEntry)

    var id: String {
        switch self {
        case .day(let label, let date): "day-\(label)-\(date.timeIntervalSince1970)"
        case .entry(let entry): entry.id.uuidString
        }
    }

    static func build(_ entries: [HistoryEntry], now: Date = Date(), calendar: Calendar = .current) -> [HistoryTimelineItem] {
        var items: [HistoryTimelineItem] = []
        var lastDay: Date?
        for entry in entries {
            let day = calendar.startOfDay(for: entry.date)
            if day != lastDay {
                items.append(.day(HistoryExport.dayLabel(entry.date, now: now, calendar: calendar), day))
                lastDay = day
            }
            items.append(.entry(entry))
        }
        return items
    }
}

private struct HistoryDaySeparator: View {
    let label: String

    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1)
            Text(label)
                .font(HiveFont.meta.weight(.semibold))
                .foregroundStyle(.secondary)
                .fixedSize()
            Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1)
        }
        .padding(.top, 4)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Botón chico con un símbolo, siempre con su etiqueta para VoiceOver y su ayuda.
struct HistoryIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(HiveFont.secondary.weight(.medium))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry
    let agent: SessionKind
    /// La búsqueda, si esta entrada coincide (para resaltarla).
    let query: String
    let isCurrentMatch: Bool
    /// El botón de copiar de cada mensaje aparece al pasar el mouse (y está en el menú contextual):
    /// siete iconitos iguales en una columna eran ruido.
    @State private var hovering = false

    var body: some View {
        Group {
            switch entry.role {
            case .marker: marker
            case .system: system
            case .user: user
            case .assistant: assistant
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            if entry.role != .marker {
                Button("Copiar el mensaje") { ExternalApps.copyToPasteboard(entry.text) }
            }
        }
        .overlay {
            if isCurrentMatch {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.accent, lineWidth: 1.5)
                    .padding(-4)
            }
        }
    }

    private var time: String { entry.date.formatted(date: .omitted, time: .shortened) }

    /// Una divisoria con lo que pasó. Un corte se lee con una frase clara («Se cortó: llegaste al
    /// límite de uso») y el código de la API queda abajo, chiquito, por si hace falta buscarlo.
    private var marker: some View {
        // «Se cortó» es una falla: va en rojo (el naranja es solo de «necesita permiso»).
        let failed = entry.text.hasPrefix(AgentEventInterpreter.stopFailureMarker)
        let label = HistoryStore.markerTitle(entry.text)
        let meaning = HistoryStore.markerMeaning(entry.text)
        let rule = Rectangle().fill((failed ? Theme.danger : Color.primary).opacity(0.2)).frame(minWidth: 12, maxHeight: 1)
        return VStack(spacing: 2) {
            HStack(spacing: 8) {
                rule
                Text("\(label.title) · \(time)")
                    .font(HiveFont.meta.weight(.semibold))
                    .foregroundStyle(failed ? AnyShapeStyle(Theme.danger) : AnyShapeStyle(.secondary))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                rule
            }
            if let code = label.code {
                Text(code)
                    .font(HiveFont.monoMeta)
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityLabel("Código del error: \(code)")
            }
        }
        .padding(.vertical, 4)
        .help(label.code.map { "\(meaning) \(String(localized: "Código del error: \($0)."))" } ?? meaning)
        .accessibilityElement(children: .combine)
    }

    private var system: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "gearshape")
                    .font(HiveFont.meta)
                Text("Aviso automático")
                    .font(HiveFont.meta.weight(.semibold))
                Text(time)
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.secondaryText)
                Spacer()
                HistoryCopyButton(text: entry.text, revealed: hovering)
            }
            .foregroundStyle(.secondary)
            Text(highlighted(HistoryRow.withoutTags(entry.text)))
                .font(HiveFont.secondary)
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    private var user: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("Vos")
                    .font(HiveFont.meta.weight(.semibold))
                Text(time)
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.secondaryText)
                Spacer()
                HistoryCopyButton(text: entry.text, revealed: hovering)
            }
            .foregroundStyle(.secondary)
            Text(highlighted(entry.text))
                .font(HiveFont.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accentFill.opacity(0.16)))
        .padding(.leading, 24)
    }

    private var assistant: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                AgentLogo(kind: agent, size: 14)
                Text(agent.label)
                    .font(HiveFont.meta.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(time)
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.secondaryText)
                Spacer()
                HistoryCopyButton(text: entry.text, revealed: hovering)
            }
            ForEach(Array(HistoryExport.blocks(entry.text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .prose(let text):
                    Text(HistoryMarkdown.attributed(text, highlight: query))
                        .font(HiveFont.body)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .code(let language, let code):
                    HistoryCodeBlock(language: language, code: code)
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private func highlighted(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        HistoryMarkdown.highlight(&result, query: query)
        return result
    }

    /// Los avisos automáticos vienen envueltos en etiquetas (<task-notification>…): se leen mejor sin ellas.
    static func withoutTags(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>\n]{1,60}>", with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// Copiar, con un tilde al copiar. `revealed` nil: siempre visible, tenue hasta que pasás el mouse
/// (bloques de código); si no, solo cuando se pasa el mouse por el mensaje.
private struct HistoryCopyButton: View {
    let text: String
    var label = String(localized: "Copiar")
    var revealed: Bool?
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        Button {
            ExternalApps.copyToPasteboard(text)
            copied = true
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(HiveFont.meta)
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .opacity(hovering || copied ? 1 : (revealed.map { $0 ? 0.6 : 0 } ?? 0.35))
        .onHover { hovering = $0 }
        .help(copied ? String(localized: "Copiado") : label)
        .accessibilityLabel(label)
    }
}

/// Un bloque ``` aparte, en monoespaciada, con su propio botón de copiar.
struct HistoryCodeBlock: View {
    let language: String?
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(language ?? String(localized: "código"))
                    .font(HiveFont.meta.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                HistoryCopyButton(text: code, label: String(localized: "Copiar el código"))
            }
            .padding(.horizontal, 10)
            .padding(.top, 5)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(HiveFont.mono)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 10)
                    .padding(.top, 2)
                    .padding(.bottom, 9)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

/// Markdown en línea (negrita, cursiva, `código`, links) más títulos y viñetas línea por línea.
enum HistoryMarkdown {
    static func attributed(_ prose: String, highlight query: String = "") -> AttributedString {
        var result = AttributedString()
        let lines = prose.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            var piece: AttributedString
            if let heading = heading(trimmed) {
                piece = inline(heading)
                piece.font = HiveFont.heading
            } else if let item = bullet(line) {
                piece = AttributedString(item.indent + "•  ") + inline(item.text)
            } else if trimmed.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }) && trimmed.count >= 3 {
                piece = AttributedString("———")
                piece.foregroundColor = .secondary
            } else {
                piece = inline(line)
            }
            result += piece
            if index < lines.count - 1 { result += AttributedString("\n") }
        }
        highlight(&result, query: query)
        return result
    }

    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    static func heading(_ line: String) -> String? {
        let hashes = line.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count), line.dropFirst(hashes.count).first == " " else { return nil }
        return String(line.dropFirst(hashes.count + 1))
    }

    static func bullet(_ line: String) -> (indent: String, text: String)? {
        let indent = line.prefix { $0 == " " }
        let rest = line.dropFirst(indent.count)
        guard rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") else { return nil }
        return (String(indent), String(rest.dropFirst(2)))
    }

    /// Pinta de miel las coincidencias de la búsqueda (sin distinguir tildes ni mayúsculas).
    static func highlight(_ text: inout AttributedString, query: String) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        let plain = String(text.characters)
        var searchStart = plain.startIndex
        while searchStart < plain.endIndex,
              let found = plain.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<plain.endIndex) {
            let lower = plain.distance(from: plain.startIndex, to: found.lowerBound)
            let length = plain.distance(from: found.lowerBound, to: found.upperBound)
            let start = text.characters.index(text.startIndex, offsetBy: lower)
            let end = text.characters.index(start, offsetBy: length)
            text[start..<end].backgroundColor = Theme.accentFill.opacity(0.4)
            searchStart = found.upperBound
        }
    }
}
