import Foundation

/// Algo que el buscador (⌘K) puede hacer además de abrir un elemento.
public enum SwitcherAction: Equatable, Sendable {
    case newSession(branch: UUID, kind: SessionKind)
    case newBranch(project: UUID)
    case newRace
    case overnightWork
    case addProject
    case setLayout(compact: Bool)
    case settings
}

/// Un resultado del buscador rápido (⌘K).
public struct SwitcherItem: Identifiable, Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        case project(UUID)
        case branch(UUID)
        case session(UUID)
        case command(project: UUID, command: UUID)
        /// Una sesión archivada: al elegirla se ve su historial.
        case archivedSession(UUID)
        case action(SwitcherAction)
        /// Un mensaje del historial («?» en el buscador): abre la sesión en esa entrada.
        case historyEntry(session: UUID, entry: UUID)
    }

    /// Tipo de resultado, para agruparlos bajo un encabezado.
    public enum Kind: Int, CaseIterable, Sendable {
        case session, branch, project, command, action, archived, history

        public var header: String {
            switch self {
            case .session: String(localized: "Sesiones")
            case .branch: String(localized: "Ramas")
            case .project: String(localized: "Proyectos")
            case .command: String(localized: "Comandos")
            case .action: String(localized: "Acciones")
            case .archived: String(localized: "Archivadas")
            case .history: String(localized: "Historial")
            }
        }
    }

    public let id: String
    public let target: Target
    public let title: String
    public let subtitle: String
    /// Texto donde se busca (título + contexto).
    public let haystack: String
    /// Para ordenar cuando no hay búsqueda.
    public let recency: Date

    public var kind: Kind {
        switch target {
        case .project: .project
        case .branch: .branch
        case .session: .session
        case .command: .command
        case .archivedSession: .archived
        case .action: .action
        case .historyEntry: .history
        }
    }
}

public enum SwitcherIndex {
    /// Con este prefijo («>nueva claude») el buscador muestra solo acciones.
    public static let actionPrefix: Character = ">"
    /// Con este prefijo («?migración») el buscador busca en el historial de las conversaciones.
    public static let historyPrefix: Character = "?"

    /// Lo que hay que buscar en el historial si la búsqueda empieza con «?» (sin el prefijo ni los
    /// espacios de los costados); nil si es una búsqueda común.
    public static func historyQuery(_ query: String) -> String? {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard text.first == historyPrefix else { return nil }
        return String(text.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Lo que hay que escribir en el buscador para buscar `text` en el historial («validación» →
    /// «?validación»). Es lo que hace el botón del panel de historial.
    public static func historySearch(_ text: String) -> String {
        "\(historyPrefix)\(text.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    /// Las sesiones (activas y archivadas) cuyo historial se puede buscar: las de Claude, Codex y Grok.
    public static func historySessionIds(_ projects: [Project]) -> [UUID] {
        projects.flatMap { $0.branches.flatMap(\.sessions) }.filter { $0.kind.reportsConversation }.map(\.id)
    }

    /// Los resultados del historial como filas del buscador: el fragmento como título y, abajo, quién
    /// lo dijo, en qué sesión y cuándo. Se saltean los de sesiones que ya no existen.
    /// El fragmento se recorta alrededor de `query` para que la coincidencia entre en una línea, y sin
    /// las marcas de Markdown («## Listo», «**validación**»), que en una fila se verían crudas (la
    /// búsqueda ya las saca; acá se repasa por si el fragmento llegó de otro lado).
    public static func historyItems(_ hits: [HistoryStore.SearchHit], query: String, in projects: [Project],
                                    now: Date = Date(), calendar: Calendar = .current) -> [SwitcherItem] {
        var places: [UUID: (project: Project, branch: Branch, session: Session)] = [:]
        for project in projects {
            for branch in project.branches {
                for session in branch.sessions { places[session.id] = (project, branch, session) }
            }
        }
        return hits.compactMap { hit in
            guard let ctx = places[hit.sessionId] else { return nil }
            let who: String
            switch hit.role {
            case .user: who = String(localized: "Vos")
            case .assistant: who = ctx.session.kind.defaultName
            case .system: who = String(localized: "Automático")
            case .marker: who = String(localized: "Aviso")
            }
            let place = ctx.project.isScratch ? ctx.project.name : "\(ctx.project.name) › \(ctx.branch.name)"
            let session = ctx.session.isArchived ? String(localized: "\(ctx.session.name) (archivada)") : ctx.session.name
            let day = HistoryExport.dayLabel(hit.date, now: now, calendar: calendar)
            let clean = HistoryExport.withoutMarkdown(hit.snippet)
            let title = HistoryExport.snippet(clean, query: query, radius: 32) ?? clean
            return SwitcherItem(id: "h-\(hit.id)", target: .historyEntry(session: hit.sessionId, entry: hit.entryId),
                                title: title,
                                subtitle: "\(who) · \(session) · \(place) · \(day)",
                                haystack: hit.snippet, recency: hit.date)
        }
    }

    /// `running`: lo que corre en cada Terminal, que es el nombre que muestra su pestaña.
    public static func items(_ projects: [Project], running: [UUID: String] = [:], includeArchived: Bool = false) -> [SwitcherItem] {
        var items: [SwitcherItem] = []
        for project in projects {
            items.append(SwitcherItem(id: "p-\(project.id)", target: .project(project.id), title: project.name,
                                      subtitle: String(localized: "Proyecto"), haystack: project.name, recency: .distantPast))
            for branch in project.branches {
                let place = project.isScratch ? project.name : "\(project.name) › \(branch.name)"
                if !project.isScratch {
                    items.append(SwitcherItem(id: "b-\(branch.id)", target: .branch(branch.id), title: branch.name,
                                              subtitle: String(localized: "Rama de \(project.name)"), haystack: "\(branch.name) \(project.name)",
                                              recency: .distantPast))
                }
                for session in branch.activeSessions {
                    let title = SessionTitle.shown(session, running: running[session.id])
                    let names = title == session.name ? title : "\(title) \(session.name)"
                    items.append(SwitcherItem(id: "s-\(session.id)", target: .session(session.id), title: title,
                                              subtitle: place,
                                              haystack: "\(names) \(session.kind.label) \(branch.name) \(project.name)",
                                              recency: session.recency))
                }
                if includeArchived {
                    for session in branch.archivedSessions {
                        items.append(SwitcherItem(id: "a-\(session.id)", target: .archivedSession(session.id), title: session.name,
                                                  subtitle: String(localized: "Archivada · \(place)"),
                                                  haystack: "\(session.name) \(session.kind.label) \(branch.name) \(project.name) archivada archived",
                                                  recency: session.archivedAt ?? session.recency))
                    }
                }
            }
            for command in project.commands {
                items.append(SwitcherItem(id: "c-\(command.id)", target: .command(project: project.id, command: command.id),
                                          title: String(localized: "Ejecutar \(command.name)"), subtitle: "\(project.name) · \(command.command)",
                                          haystack: "ejecutar correr run \(command.name) \(command.command) \(project.name)",
                                          recency: .distantPast))
            }
        }
        return items
    }

    /// Lo que se puede hacer desde el buscador: sesiones nuevas en cada rama, ramas nuevas,
    /// agregar proyectos, cambiar de vista y abrir los ajustes. Las sesiones de un agente de
    /// `missingAgents` (no instalado) dicen «No instalado» y el comando para instalarlo.
    public static func actions(projects: [Project], compactLayout: Bool = false,
                               missingAgents: Set<SessionKind> = []) -> [SwitcherItem] {
        var items: [SwitcherItem] = [
            SwitcherItem(id: "x-add-project", target: .action(.addProject), title: String(localized: "Agregar proyecto…"),
                         subtitle: String(localized: "Elegí la carpeta de un repo de git"),
                         haystack: "agregar proyecto repo repositorio carpeta abrir sumar add open project folder repository", recency: .distantPast),
            SwitcherItem(id: "x-layout", target: .action(.setLayout(compact: !compactLayout)),
                         title: compactLayout ? String(localized: "Cambiar a vista de árbol") : String(localized: "Cambiar a vista compacta"),
                         subtitle: compactLayout ? String(localized: "Proyectos, ramas y sesiones en la barra lateral") : String(localized: "Proyectos en una barra angosta y sesiones como pestañas"),
                         haystack: "cambiar vista layout compacta arbol pestañas barra lateral sidebar switch view compact tree tabs", recency: .distantPast),
            SwitcherItem(id: "x-settings", target: .action(.settings), title: String(localized: "Ajustes…"),
                         subtitle: String(localized: "Terminal, avisos, editor e historial"),
                         haystack: "ajustes preferencias configuracion opciones settings preferences options", recency: .distantPast),
        ]
        if projects.contains(where: { !$0.isScratch }) {
            items.append(SwitcherItem(id: "x-race", target: .action(.newRace), title: String(localized: "Nueva carrera…"),
                                      subtitle: String(localized: "El mismo pedido a dos o tres IAs"),
                                      haystack: "nueva carrera comparar ias varias race compare agents", recency: .distantPast))
            items.append(SwitcherItem(id: "x-night", target: .action(.overnightWork), title: String(localized: "Trabajo de noche…"),
                                      subtitle: String(localized: "Tareas que las IAs hacen solas, de a una"),
                                      haystack: "trabajo de noche tareas lista cola overnight work tasks queue", recency: .distantPast))
        }
        for project in projects {
            if !project.isScratch {
                items.append(SwitcherItem(id: "x-branch-\(project.id)", target: .action(.newBranch(project: project.id)),
                                          title: String(localized: "Nueva rama en \(project.name)…"), subtitle: String(localized: "Worktree propio o carpeta principal"),
                                          haystack: "nueva rama crear new create branch worktree \(project.name)", recency: .distantPast))
            }
            for branch in project.branches {
                // La rama, acortada por el medio: si la fila no entra, que no se pierda el proyecto.
                let place = project.isScratch ? project.name : "\(project.name) › \(branch.name.middleTruncated(max: 28))"
                let recency = branch.activeSessions.map(\.recency).max() ?? .distantPast
                for kind in SessionKind.allCases {
                    let subtitle = missingAgents.contains(kind) ? String(localized: "No instalado · \(kind.installHint)")
                        : kind.isAgent ? String(localized: "Agente nuevo en esa carpeta") : String(localized: "Tu shell en esa carpeta")
                    items.append(SwitcherItem(
                        id: "x-new-\(branch.id)-\(kind.rawValue)", target: .action(.newSession(branch: branch.id, kind: kind)),
                        title: String(localized: "Nueva sesión de \(kind.label) en \(place)"), subtitle: subtitle,
                        haystack: "nueva sesion crear abrir new session create open \(kind.label) \(kind.defaultName) \(kind.binary ?? "shell") \(branch.name) \(project.name)",
                        recency: recency))
                }
            }
        }
        return items
    }

    /// Busca en proyectos, ramas, sesiones y comandos. Con `includeArchived` suma las sesiones
    /// archivadas (siempre al final). Con `includeActions` suma las acciones cuyo título empieza
    /// con lo que escribiste; con el prefijo «>» muestra solo acciones. Con «?» no devuelve nada:
    /// la búsqueda en el historial lee archivos y la hace la vista fuera del hilo principal
    /// (`HistoryStore.search` y después `historyItems`).
    public static func search(_ query: String, in projects: [Project], running: [UUID: String] = [:], limit: Int = 40,
                              includeArchived: Bool = false, includeActions: Bool = false,
                              compactLayout: Bool = false, missingAgents: Set<SessionKind> = []) -> [SwitcherItem] {
        if historyQuery(query) != nil { return [] }
        let parsed = parse(query)
        if parsed.actionsOnly {
            return rank(parsed.text, actions(projects: projects, compactLayout: compactLayout, missingAgents: missingAgents),
                        limit: limit, minimumScore: 0, fuzzyInTitleOnly: true)
        }
        let all = items(projects, running: running, includeArchived: includeArchived)
        let q = parsed.text
        guard !q.isEmpty else {
            // Sin búsqueda: las sesiones usadas más recientemente y después los proyectos.
            let sessions = all.filter { $0.kind == .session }
                .sorted { $0.recency > $1.recency }
                .prefix(8)
            let projects = all.filter { $0.kind == .project }
            return Array(sessions) + projects
        }
        var results = rank(q, all, limit: limit, minimumScore: 0)
        if includeActions {
            // Sin «>», solo las acciones cuyo título empieza así («nueva…», «ajus…»): si no,
            // escribir el nombre de un proyecto llenaría la lista de «Nueva sesión en…».
            let actions = rank(q, actions(projects: projects, compactLayout: compactLayout, missingAgents: missingAgents),
                               limit: limit, minimumScore: 100)
            let archivedStart = results.firstIndex { $0.kind == .archived } ?? results.endIndex
            results.insert(contentsOf: actions, at: archivedStart)
            results = Array(results.prefix(limit))
        }
        return results
    }

    /// Partes del título que coinciden con la búsqueda (en caracteres), para resaltarlas. Sigue
    /// el mismo criterio que el puntaje: el texto seguido (mejor si empieza una palabra), cada
    /// palabra por separado o, como último recurso, las letras en orden.
    public static func highlights(_ query: String, in title: String) -> [Range<Int>] {
        let q = Array(parse(query).text)
        guard !q.isEmpty else { return [] }
        // Título normalizado letra por letra, recordando de qué carácter original viene cada una.
        var folded: [Character] = []
        var origin: [Int] = []
        for (index, char) in title.enumerated() {
            for piece in normalize(String(char)) {
                folded.append(piece)
                origin.append(index)
            }
        }
        func span(_ start: Int, _ length: Int) -> Range<Int> { origin[start]..<(origin[start + length - 1] + 1) }

        if let start = occurrence(of: q, in: folded) { return [span(start, q.count)] }
        let words = q.split(separator: " ").map(Array.init)
        if words.count > 1 {
            var ranges: [Range<Int>] = []
            for word in words {
                guard let start = occurrence(of: word, in: folded) else { ranges = []; break }
                ranges.append(span(start, word.count))
            }
            if !ranges.isEmpty { return merge(ranges) }
        }
        var ranges: [Range<Int>] = []
        var next = q.startIndex
        for (position, char) in folded.enumerated() where next < q.endIndex && q[next] == char {
            ranges.append(span(position, 1))
            next += 1
        }
        return next == q.endIndex ? merge(ranges) : []
    }

    /// Prefijo del título > comienzo de palabra > contiene > todas las palabras > letras en orden.
    static func score(_ q: String, title: String, haystack: String) -> Int? {
        if title.hasPrefix(q) { return 100 }
        if title.split(separator: " ").contains(where: { $0.hasPrefix(q) }) { return 80 }
        if title.contains(q) { return 60 }
        if haystack.contains(q) { return 40 }
        let words = q.split(separator: " ")
        if words.count > 1 && words.allSatisfy({ haystack.contains($0) }) { return 30 }
        var rest = Substring(q)
        for char in haystack where rest.first == char { rest = rest.dropFirst() }
        return rest.isEmpty ? 10 : nil
    }

    static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es"))
    }

    /// Separa el prefijo de acciones (o el del historial) y normaliza el resto.
    static func parse(_ query: String) -> (actionsOnly: Bool, text: String) {
        var text = query.trimmingCharacters(in: .whitespaces)
        let actionsOnly = text.first == actionPrefix
        if actionsOnly || text.first == historyPrefix { text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces) }
        return (actionsOnly, normalize(text))
    }

    /// Ordena por puntaje (las archivadas, con menos) y, si empatan, por uso reciente. Con
    /// `fuzzyInTitleOnly`, las letras sueltas en orden tienen que estar en el título: las acciones
    /// tienen contextos largos donde casi cualquier combinación de letras aparece.
    private static func rank(_ q: String, _ items: [SwitcherItem], limit: Int, minimumScore: Int,
                             fuzzyInTitleOnly: Bool = false) -> [SwitcherItem] {
        guard !q.isEmpty else { return Array(items.prefix(limit)) }
        var scored: [(item: SwitcherItem, score: Int)] = []
        for item in items {
            let title = normalize(item.title)
            guard let value = score(q, title: title, haystack: normalize(item.haystack)), value >= minimumScore else { continue }
            if fuzzyInTitleOnly && value == 10 && score(q, title: title, haystack: title) == nil { continue }
            scored.append((item, item.kind == .archived ? value - 1_000 : value))
        }
        scored.sort { a, b in a.score != b.score ? a.score > b.score : a.item.recency > b.item.recency }
        return scored.prefix(limit).map(\.item)
    }

    /// Dónde aparece `needle`: mejor al comienzo de una palabra; si no, la primera vez.
    private static func occurrence(of needle: [Character], in text: [Character]) -> Int? {
        guard !needle.isEmpty, needle.count <= text.count else { return nil }
        var first: Int?
        for start in 0...(text.count - needle.count) where text[start..<(start + needle.count)].elementsEqual(needle) {
            if start == 0 || !(text[start - 1].isLetter || text[start - 1].isNumber) { return start }
            if first == nil { first = start }
        }
        return first
    }

    private static func merge(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var merged: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}
