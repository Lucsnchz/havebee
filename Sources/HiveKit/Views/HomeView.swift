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

    /// Todas las sesiones sin archivar, primero lo más reciente.
    static func items(_ projects: [Project]) -> [Item] {
        projects.flatMap { project in
            project.branches.flatMap { branch in
                branch.activeSessions.map { Item(project: project, branch: branch, session: $0) }
            }
        }
        .sorted { $0.session.recency > $1.session.recency }
    }

    /// Cuántas recientes: dos filas, y seis como mínimo.
    static func recentLimit(columns: Int) -> Int { max(6, columns * 2) }

    /// «Necesitan permiso», «Se cortaron», «Quedaron a medias», «Tu turno», «Trabajando», «En pausa» y las
    /// más recientes del resto. Los grupos vacíos no se incluyen. Dentro de cada grupo, primero lo más reciente.
    static func build(projects: [Project], columns: Int = 1, status: (UUID) -> SessionStatus?) -> [Group] {
        let all = items(projects)
        let attention = all.filter { status($0.id) == .attention }
        let failed = all.filter { status($0.id)?.isFailure == true }
        let interrupted = all.filter { $0.session.wasInterrupted(status: status($0.id)) }
        let waiting = all.filter { status($0.id) == .waiting }
        let working = all.filter { status($0.id) == .working }
        let paused = all.filter { status($0.id) == .paused }
        let shown = Set((attention + failed + interrupted + waiting + working + paused).map(\.id))
        let recent = Array(all.filter { !shown.contains($0.id) }.prefix(recentLimit(columns: columns)))
        return [
            Group(title: "Necesitan permiso", glyph: .attention, items: attention),
            Group(title: "Se cortaron", glyph: .failed, items: failed),
            Group(title: "Quedaron a medias", glyph: .none, items: interrupted, isInterrupted: true),
            Group(title: "Tu turno", glyph: .pending, items: waiting),
            Group(title: "Trabajando", glyph: .working, items: working),
            Group(title: "En pausa", glyph: .paused, items: paused),
            Group(title: "Recientes", glyph: .none, items: recent),
        ].filter { !$0.items.isEmpty }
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
        let rest = switch interrupted {
        case 0: ""
        case 1: " Una quedó a medias."
        default: " \(interrupted) quedaron a medias."
        }
        switch (waiting, working) {
        case (0, 0):
            if interrupted == 0 { return "Nada te espera por ahora." }
            return interrupted == 1 ? "Una sesión quedó a medias." : "\(interrupted) sesiones quedaron a medias."
        case (_, 0): return (waiting == 1 ? "Una sesión te espera." : "\(waiting) sesiones te esperan.") + rest
        case (0, _): return (working == 1 ? "Una sesión está trabajando." : "\(working) sesiones están trabajando.") + rest
        default:
            let first = waiting == 1 ? "Una sesión te espera" : "\(waiting) sesiones te esperan"
            return first + (working == 1 ? " y una está trabajando." : " y \(working) están trabajando.") + rest
        }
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
        let groups = HomeSessionGroups.build(projects: store.projects, columns: columns, status: {
            $0 == replies.openId ? replies.heldStatus : store.runtimes[$0]?.status
        })
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header(groups)
                    if groups.isEmpty {
                        emptyState
                    } else {
                        grid(HomeSessionGroups.rows(groups, columns: columns, expanded: replies.openId), columns: columns, expanded: replies.openId)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .padding(.horizontal, 32)
                .padding(.vertical, 28)
            }
            // Desplegada, la tarjeta puede terminar más abajo que la ventana: el campo tiene que quedar a la vista.
            .onChange(of: replies.answerHeight) {
                if let id = replies.openId { scroll.scrollTo(id.uuidString) }
            }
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

    private func grid(_ rows: [HomeSessionGroups.Row], columns: Int, expanded: UUID?) -> some View {
        let blocks = rows.map { row in
            row.placements.map { placement in
                HomeLayout.Block(span: placement.span, cards: placement.group.items.count,
                                 expanded: placement.group.items.firstIndex { $0.id == expanded })
            }
        }
        let groups = rows.flatMap(\.placements).map(\.group)
        // «Responder a varias» va una sola vez, en «Tu turno» o, si no hay, en «Se cortaron».
        let several = groups.flatMap(\.items).filter { store.replyGate($0.id) == .open }.count > 1
        let host = several ? (groups.first { $0.glyph == .pending } ?? groups.first { $0.glyph == .failed })?.id : nil
        let cells = rows.flatMap(\.placements).flatMap { [Cell.title($0.group)] + $0.group.items.map(Cell.card) }
        return HomeLayout(columns: columns, rows: blocks) {
            ForEach(cells) { cell in
                switch cell {
                case .title(let group): HomeGroupTitle(group: group, offersReplyToMany: group.id == host)
                case .card(let item): HomeSessionCard(project: item.project, branch: item.branch, session: item.session, monitor: monitor)
                }
            }
        }
    }

    private func header(_ groups: [HomeSessionGroups.Group]) -> some View {
        let waiting = groups.filter { [.attention, .failed, .pending].contains($0.glyph) }.map(\.items.count).reduce(0, +)
        let working = groups.first { $0.title == "Trabajando" }?.items.count ?? 0
        let interrupted = groups.first(where: \.isInterrupted)?.items.count ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            Text("Inicio")
                .font(.system(size: 26, weight: .bold))
            Text(HomeSessionGroups.summary(waiting: waiting, working: working, interrupted: interrupted))
                .font(.title3)
                .foregroundStyle(.secondary)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Todavía no abriste ninguna sesión.")
                .font(.headline)
            Text("Elegí un proyecto o una rama en la barra lateral y abrí Claude, Codex, Gemini, Grok o una terminal.")
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
                .font(.headline)
            Text("\(group.items.count)")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(.quaternary, in: Capsule())
            if group.isInterrupted { resumeControls }
            if offersReplyToMany {
                Button("Responder a varias") { store.homeReplies.showsMany = true }
                    .controlSize(.small)
                    .padding(.leading, 5)
                    .help("Mandar la misma respuesta a varias sesiones; antes ves a cuáles va")
            }
        }
        // El lugar lo da `HomeLayout`: el mismo alto con cualquier ícono, para que las tarjetas empiecen parejas.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// «Retomar las 3» y lo que cuesta. Cuenta solo las que se pueden retomar; las otras dicen por qué no.
    @ViewBuilder
    private var resumeControls: some View {
        let ready = group.items.filter { store.interruptedState($0.session, branch: $0.branch, project: $0.project) == .ready }.map(\.id)
        if !ready.isEmpty {
            Button(ready.count == 1 ? "Retomar" : "Retomar las \(ready.count)") { store.resumeInterrupted(ready) }
                .buttonStyle(.hiveProminent)
                .controlSize(.small)
                .padding(.leading, 5)
                .help("Siguen trabajando sin que tengas que abrirlas. También podés abrir una sola: sigue al abrirla.")
            Text(ready.count == 1 ? "Sigue donde quedó y gasta de tu límite." : "Cada una sigue donde quedó y gasta de tu límite.")
                .font(HiveFont.meta)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
        }
    }
}
