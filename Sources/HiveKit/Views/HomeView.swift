import HiveCore
import SwiftUI

/// Sesiones de todos los proyectos agrupadas por lo que necesitan de vos (para el Inicio).
struct HomeSessionGroups {
    struct Item: Identifiable {
        let project: Project
        let branch: Branch
        let session: Session
        var id: UUID { session.id }
    }

    struct Group: Identifiable {
        let title: String
        /// El estado que junta al grupo, dibujado como en el sidebar y las tarjetas (`.none` en
        /// «Recientes», que no es un estado: lleva el ícono del historial).
        let glyph: StatusGlyph
        let items: [Item]
        /// Las que quedaron a medias: se pueden retomar todas juntas desde el título.
        var isInterrupted = false
        var id: String { title }
    }

    /// En qué grupo va una sesión, de arriba a abajo.
    enum Section: CaseIterable {
        case attention, failed, interrupted, waiting, working, paused, recent

        /// `unseen`: algo terminó sin que la miraras, aunque el estado no lo diga (un comando de una Terminal).
        init(_ session: Session, status: SessionStatus?, unseen: Bool) {
            self = switch status {
            case .attention: .attention
            case .waiting: .waiting
            case .working: .working
            case .paused: .paused
            case let status where status?.isFailure == true: .failed
            default: session.wasInterrupted(status: status) ? .interrupted : unseen ? .waiting : .recent
            }
        }

        var title: String {
            switch self {
            case .attention: String(localized: "Necesitan permiso")
            case .failed: String(localized: "Se cortaron")
            case .interrupted: String(localized: "Quedaron a medias")
            case .waiting: String(localized: "Tu turno")
            case .working: String(localized: "Trabajando")
            case .paused: String(localized: "En pausa")
            case .recent: String(localized: "Recientes")
            }
        }

        var glyph: StatusGlyph {
            switch self {
            case .attention: .attention
            case .failed: .failed
            case .waiting: .pending
            case .working: .working
            case .paused: .paused
            case .interrupted, .recent: .none
            }
        }
    }

    /// Dónde estaba cada tarjeta al desplegar una. Mientras escribís ninguna cambia de lugar, aunque otra
    /// sesión termine o pida permiso: se te correría el campo debajo del mouse.
    struct Places: Equatable {
        /// Las sesiones en el orden en que se veían.
        fileprivate let order: [UUID: Int]
        let sections: [UUID: Section]

        init(_ projects: [Project], status: (UUID) -> SessionStatus?, unseen: (UUID) -> Bool, news: (UUID) -> Date? = { _ in nil }) {
            let items = HomeSessionGroups.items(projects, news: news)
            order = Dictionary(uniqueKeysWithValues: zip(items.map(\.id), 0...))
            sections = Dictionary(uniqueKeysWithValues: items.map { ($0.id, Section($0.session, status: status($0.id), unseen: unseen($0.id))) })
        }

        func count(_ sections: Section...) -> Int { self.sections.values.filter(sections.contains).count }
    }

    /// Todas las sesiones sin archivar, primero lo más reciente. `news`: la hora de lo que pasó sin que la miraras,
    /// que es la que dice la tarjeta (una Terminal no anota cuándo se usó).
    static func items(_ projects: [Project], news: (UUID) -> Date? = { _ in nil }) -> [Item] {
        projects.flatMap { project in
            project.branches.flatMap { branch in
                branch.activeSessions.map { Item(project: project, branch: branch, session: $0) }
            }
        }
        .sorted { (news($0.id) ?? $0.session.recency) > (news($1.id) ?? $1.session.recency) }
    }

    /// Cuántas recientes: dos filas, y seis como mínimo.
    static func recentLimit(columns: Int) -> Int { max(6, columns * 2) }

    /// «Necesitan permiso», «Se cortaron», «Quedaron a medias», «Tu turno», «Trabajando», «En pausa» y las
    /// más recientes del resto. Los grupos vacíos no se incluyen. Dentro de cada grupo, primero lo más reciente.
    static func build(projects: [Project], columns: Int = 1, status: (UUID) -> SessionStatus?, unseen: (UUID) -> Bool = { _ in false }) -> [Group] {
        build(projects: projects, columns: columns, places: Places(projects, status: status, unseen: unseen))
    }

    /// Con las tarjetas donde las dejó `places`. Las sesiones nuevas van al final de «Recientes»: es la última
    /// fila, así que no corren a nadie.
    static func build(projects: [Project], columns: Int, places: Places) -> [Group] {
        let all = items(projects)
        let known = all.filter { places.order[$0.id] != nil }.sorted { places.order[$0.id]! < places.order[$1.id]! }
        let new = all.filter { places.order[$0.id] == nil }
        return Section.allCases.compactMap { section in
            var items = known.filter { places.sections[$0.id] == section }
            if section == .recent { items = items.prefix(recentLimit(columns: columns)) + new }
            return items.isEmpty ? nil : Group(title: section.title, glyph: section.glyph, items: items, isInterrupted: section == .interrupted)
        }
    }

    /// Ancho mínimo de una tarjeta y espacio entre ellas. Cinco por fila en un monitor de 1920.
    static let cardMinWidth: CGFloat = 300
    static let spacing: CGFloat = 16
    static let maxColumns = 5

    /// Cuántas tarjetas entran por fila en `width`.
    static func columns(for width: CGFloat) -> Int {
        max(1, min(maxColumns, Int((width + spacing) / (cardMinWidth + spacing))))
    }

    /// Un grupo en su fila, con cuántas columnas ocupa.
    struct Placement: Identifiable {
        let group: Group
        let span: Int
        var id: String { group.id }
    }

    struct Row: Identifiable {
        let placements: [Placement]
        var id: String { placements.map(\.id).joined(separator: "+") }
    }

    /// Los grupos van uno al lado del otro: cada uno ocupa tantas columnas como tarjetas tenga
    /// (hasta el ancho entero) y, si no entra en lo que queda de la fila, pasa a la siguiente. Con una
    /// sesión en cada grupo, «Necesitan permiso», «Tu turno» y «Trabajando» quedan en una sola fila
    /// en vez de una debajo de la otra. «Recientes» y «Quedaron a medias» usan todo el ancho, en su propia fila.
    /// `expanded`: la tarjeta desplegada. Su grupo suma una columna solo si entra en la misma fila: lo que
    /// tocaste no puede saltar a otro lado.
    static func rows(_ groups: [Group], columns: Int, expanded: UUID? = nil) -> [Row] {
        var rows: [[Placement]] = []
        var used = columns
        for group in groups {
            var span = group.glyph == .none ? columns : min(max(group.items.count, 1), columns)
            if used + span > columns {
                rows.append([])
                used = 0
            }
            if used + span < columns, group.items.contains(where: { $0.id == expanded }) { span += 1 }
            rows[rows.count - 1].append(Placement(group: group, span: span))
            used += span
        }
        return rows.map(Row.init)
    }

    /// La línea de arriba del Inicio: «2 sesiones te esperan y una está trabajando. 3 quedaron a medias.»
    static func summary(waiting: Int, working: Int, interrupted: Int) -> String {
        let rest: String? = switch interrupted {
        case 0: nil
        case 1: String(localized: "Una quedó a medias.")
        default: String(localized: "\(interrupted) quedaron a medias.")
        }
        let first: String
        switch (waiting, working) {
        case (0, 0):
            if interrupted == 0 { return String(localized: "Nada te espera por ahora.") }
            return interrupted == 1 ? String(localized: "Una sesión quedó a medias.") : String(localized: "\(interrupted) sesiones quedaron a medias.")
        case (_, 0): first = waiting == 1 ? String(localized: "Una sesión te espera.") : String(localized: "\(waiting) sesiones te esperan.")
        case (0, _): first = working == 1 ? String(localized: "Una sesión está trabajando.") : String(localized: "\(working) sesiones están trabajando.")
        case (1, 1): first = String(localized: "Una sesión te espera y una está trabajando.")
        case (1, _): first = String(localized: "Una sesión te espera y \(working) están trabajando.")
        case (_, 1): first = String(localized: "\(waiting) sesiones te esperan y una está trabajando.")
        default: first = String(localized: "\(waiting) sesiones te esperan y \(working) están trabajando.")
        }
        return [first, rest].compactMap { $0 }.joined(separator: " ")
    }
}

/// Inicio: lo que te espera en todos tus proyectos, sin tener que recorrer el árbol.
struct HomeView: View {
    @Environment(AppStore.self) private var store
    var monitor: UsageMonitor = .shared
    /// El ancho del contenido, para saber cuántas tarjetas entran por fila.
    @State private var width: CGFloat = 0

    var body: some View {
        let columns = HomeSessionGroups.columns(for: width)
        let replies = store.homeReplies
        // La desplegada se pudo archivar o quitar.
        let expanded = replies.openId.flatMap { store.sessionContext($0)?.session.isArchived == false ? $0 : nil }
        let now = store.homePlaces
        let places = expanded == nil ? now : replies.places ?? now
        let groups = HomeSessionGroups.build(projects: store.projects, columns: columns, places: places)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header(now)
                    ForEach(store.races) { RacePanel(race: $0) }
                    if !store.night.errands.isEmpty { NightPanel() }
                    if groups.isEmpty {
                        emptyState
                    } else {
                        grid(HomeSessionGroups.rows(groups, columns: columns, expanded: expanded), columns: columns, expanded: expanded,
                             changed: Set(now.sections.filter { $0.value != places.sections[$0.key] ?? .recent }.keys))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .padding(.horizontal, 32)
                .padding(.vertical, 28)
            }
            // Desplegada, la tarjeta puede terminar más abajo que la ventana: el campo tiene que quedar a la vista. Va
            // por el final porque una más alta que la ventana mostraría el principio.
            .onAppear { replies.reveal = { scroll.scrollTo($0.uuidString, anchor: .bottom) } }
        }
        .navigationTitle("Inicio")
        .onDisappear { replies.close() }
        .task { monitor.attach(store) }
    }

    /// Un título de grupo o una tarjeta, en el orden en que los ubica `HomeLayout`.
    private enum Cell: Identifiable {
        case title(HomeSessionGroups.Group)
        case card(HomeSessionGroups.Item)

        var id: String {
            switch self {
            case .title(let group): group.id
            case .card(let item): item.id.uuidString
            }
        }
    }

    /// `changed`: las que ya no están en el estado que dice el título de su grupo.
    private func grid(_ rows: [HomeSessionGroups.Row], columns: Int, expanded: UUID?, changed: Set<UUID>) -> some View {
        let blocks = rows.map { row in
            row.placements.map { placement in
                HomeLayout.Block(span: placement.span, cards: placement.group.items.count,
                                 expanded: placement.group.items.firstIndex { $0.id == expanded })
            }
        }
        let groups = rows.flatMap(\.placements).map(\.group)
        // «Responder a varias» va una sola vez, en «Tu turno» o, si no hay, en «Se cortaron».
        // Con algo a medio escribir ahí queda siempre: si no, no lo podrías mandar ni borrar.
        let hasText = store.homeReplies.hasManyText
        let several = groups.flatMap(\.items).filter { store.replyGate($0.id) == .open }.count > 1
        let host = several || hasText
            ? (groups.first { $0.glyph == .pending } ?? groups.first { $0.glyph == .failed } ?? (hasText ? groups.first : nil))?.id : nil
        let cells = rows.flatMap(\.placements).flatMap { [Cell.title($0.group)] + $0.group.items.map(Cell.card) }
        return HomeLayout(columns: columns, rows: blocks, expanded: expanded) {
            ForEach(cells) { cell in
                switch cell {
                case .title(let group): HomeGroupTitle(group: group, offersReplyToMany: group.id == host)
                case .card(let item):
                    HomeSessionCard(project: item.project, branch: item.branch, session: item.session, monitor: monitor,
                                    changedState: changed.contains(item.id))
                }
            }
        }
    }

    private func header(_ now: HomeSessionGroups.Places) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Inicio")
                    .font(HiveFont.welcome)
                Text(HomeSessionGroups.summary(waiting: now.count(.attention, .failed, .waiting), working: now.count(.working),
                                               interrupted: now.count(.interrupted)))
                    .font(HiveFont.lead)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if !store.repoProjects.isEmpty {
                Button { store.raceTarget = .new } label: { Label("Nueva carrera", systemImage: "flag.checkered") }
                    .help("El mismo pedido a dos o tres IAs, para quedarte con el mejor resultado")
                // Con tareas en la lista, el panel de abajo ya lleva a ella.
                if store.night.errands.isEmpty {
                    Button { store.showsNight = true } label: { Label("Trabajo de noche", systemImage: "moon.stars") }
                        .help("Dejar tareas para que las IAs las hagan solas, de a una")
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Todavía no abriste ninguna sesión.")
                .font(HiveFont.heading)
            Text("Elegí un proyecto a la izquierda y abrí Claude, Codex, Gemini, Grok o una terminal.")
                .foregroundStyle(.secondary)
            // Archivaste las que quedaban: igual lo tenés que poder ver o borrar.
            if store.homeReplies.hasManyText {
                HStack(spacing: 8) {
                    Text("Quedó un texto sin mandar.")
                    ReplyToManyButton()
                }
                .padding(.top, 4)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct ReplyToManyButton: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Button("Responder a varias") { store.homeReplies.showsMany = true }
            .controlSize(.small)
            .help("Mandar la misma respuesta a varias sesiones; antes ves a cuáles va")
    }
}

private struct HomeGroupTitle: View {
    @Environment(AppStore.self) private var store
    let group: HomeSessionGroups.Group
    var offersReplyToMany = false

    var body: some View {
        HStack(spacing: 7) {
            Group {
                if group.glyph == .none {
                    Image(systemName: group.isInterrupted ? "arrow.uturn.forward" : "clock.arrow.circlepath")
                        .foregroundStyle(.secondary)
                } else {
                    StatusGlyphView(glyph: group.glyph, size: 12)
                }
            }
            .frame(width: 18)
            .accessibilityHidden(true)
            Text(group.title)
                .font(HiveFont.heading)
            Text("\(group.items.count)")
                .font(HiveFont.meta.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(.quaternary, in: Capsule())
            if group.isInterrupted { resumeControls }
            if offersReplyToMany { ReplyToManyButton().padding(.leading, 5) }
        }
        // El lugar lo da `HomeLayout`: el mismo alto con cualquier ícono, para que las tarjetas empiecen parejas.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// «Retomar las 3» y lo que cuesta. Cuenta solo las que se pueden retomar; las otras dicen por qué no.
    @ViewBuilder
    private var resumeControls: some View {
        let ready = store.resumable(group.items.map(\.id))
        if !ready.isEmpty {
            Button(ready.count == 1 ? "Retomar" : "Retomar las \(ready.count)") { store.resumeInterrupted(ready) }
                .buttonStyle(.hiveProminent)
                .controlSize(.small)
                .padding(.leading, 5)
                .help(group.items.contains { $0.session.pendingWork?.onlyIfAsked == true } ? "Siguen trabajando sin que tengas que abrirlas."
                      : "Siguen trabajando sin que tengas que abrirlas. También podés abrir una sola: sigue al abrirla.")
            Text(ready.count == 1 ? "Sigue donde quedó y gasta de tu límite." : "Cada una sigue donde quedó y gasta de tu límite.")
                .font(HiveFont.meta)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
        }
    }
}
