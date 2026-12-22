import Foundation

/// Consultas y cambios sobre la lista de proyectos. Todo es puro: el store solo los aplica.
extension Array where Element == Project {
    public var repos: [Project] { filter { !$0.isScratch } }
    public var scratch: Project? { first(where: \.isScratch) }

    public func project(_ id: UUID) -> Project? {
        first { $0.id == id }
    }

    public func branchContext(_ id: UUID) -> (project: Project, branch: Branch)? {
        for p in self {
            if let b = p.branches.first(where: { $0.id == id }) { return (p, b) }
        }
        return nil
    }

    public func sessionContext(_ id: UUID) -> (project: Project, branch: Branch, session: Session)? {
        for p in self {
            for b in p.branches {
                if let s = b.sessions.first(where: { $0.id == id }) { return (p, b, s) }
            }
        }
        return nil
    }

    /// Proyecto al que pertenece un elemento del sidebar.
    public func projectId(of item: SidebarItem?) -> UUID? {
        switch item {
        case .project(let id)?: project(id)?.id
        case .branch(let id)?: branchContext(id)?.project.id
        case .session(let id)?: sessionContext(id)?.project.id
        case nil: nil
        }
    }

    public func contains(_ item: SidebarItem?, inProject projectId: UUID) -> Bool {
        self.projectId(of: item) == projectId
    }

    /// IDs de conversación de agentes de un tipo ya usados por otras sesiones.
    public func claimedAgentIds(_ kind: SessionKind, except sessionId: UUID) -> Set<String> {
        Set(flatMap(\.allSessions).filter { $0.kind == kind && $0.id != sessionId }.compactMap(\.agentSessionId))
    }

    // MARK: Cambios

    @discardableResult
    public mutating func updateProject(_ id: UUID, _ body: (inout Project) -> Void) -> Bool {
        guard let i = firstIndex(where: { $0.id == id }) else { return false }
        body(&self[i])
        return true
    }

    @discardableResult
    public mutating func updateBranch(_ id: UUID, _ body: (inout Branch) -> Void) -> Bool {
        for pi in indices {
            if let bi = self[pi].branches.firstIndex(where: { $0.id == id }) {
                body(&self[pi].branches[bi])
                return true
            }
        }
        return false
    }

    @discardableResult
    public mutating func updateSession(_ id: UUID, _ body: (inout Session) -> Void) -> Bool {
        for pi in indices {
            for bi in self[pi].branches.indices {
                if let si = self[pi].branches[bi].sessions.firstIndex(where: { $0.id == id }) {
                    body(&self[pi].branches[bi].sessions[si])
                    return true
                }
            }
        }
        return false
    }

    /// El número para la pestaña de una sesión nueva: el último más 1, así queda al final. Antes toman el suyo
    /// las que no tienen (llegaron de otra computadora con una versión anterior): si no, quedarían después.
    /// Nil si las pestañas siguen el orden de las ramas.
    public mutating func takeTabOrder(in projectId: UUID) -> Double? {
        guard let project = project(projectId), ProjectTabs.hasManualOrder(project) else { return nil }
        let numbered = ProjectTabs.numbered(project)
        updateProject(projectId) { $0 = numbered }
        return ProjectTabs.nextOrder(in: numbered)
    }

    /// Agrega un repo antes de «Terminales», que siempre queda último.
    public mutating func insertRepo(_ project: Project) {
        insert(project, at: firstIndex(where: \.isScratch) ?? endIndex)
    }

    /// Crea «Terminales» si no existe y lo deja último.
    public mutating func ensureScratch(home: String) {
        if let index = firstIndex(where: \.isScratch) {
            if index != count - 1 { append(remove(at: index)) }
            return
        }
        append(.scratch(home: home))
    }

    // MARK: Orden

    /// Mueve repos (los índices son de la lista sin «Terminales», como la muestra el sidebar).
    public mutating func moveRepos(fromOffsets source: IndexSet, toOffset destination: Int) {
        var repos = self.repos
        repos.moveItems(fromOffsets: source, toOffset: destination)
        self = repos + (scratch.map { [$0] } ?? [])
    }

    /// Posición de un elemento entre sus hermanos visibles: (índice, cantidad).
    public func position(of item: SidebarItem) -> (index: Int, count: Int)? {
        switch item {
        case .project(let id):
            let repos = self.repos
            return repos.firstIndex { $0.id == id }.map { ($0, repos.count) }
        case .branch(let id):
            guard let ctx = branchContext(id) else { return nil }
            return ctx.project.branches.firstIndex { $0.id == id }.map { ($0, ctx.project.branches.count) }
        case .session(let id):
            guard let ctx = sessionContext(id) else { return nil }
            let active = ctx.branch.activeSessions
            return active.firstIndex { $0.id == id }.map { ($0, active.count) }
        }
    }

    /// Sube (-1) o baja (+1) un elemento un lugar entre sus hermanos. Devuelve si se movió.
    @discardableResult
    public mutating func move(_ item: SidebarItem, by delta: Int) -> Bool {
        guard let (index, count) = position(of: item) else { return false }
        let target = index + delta
        guard target >= 0, target < count else { return false }
        let destination = delta > 0 ? target + 1 : target
        switch item {
        case .project:
            moveRepos(fromOffsets: [index], toOffset: destination)
        case .branch(let id):
            guard let ctx = branchContext(id) else { return false }
            updateProject(ctx.project.id) { $0.branches.moveItems(fromOffsets: [index], toOffset: destination) }
        case .session(let id):
            guard let ctx = sessionContext(id) else { return false }
            moveSessions(in: ctx.branch.id, fromOffsets: [index], toOffset: destination)
        }
        return true
    }

    /// Mueve sesiones visibles dentro de su rama. Si las pestañas tienen un orden a mano, la de cada una que
    /// se movió va al lado de su vecina nueva; las de las otras ramas quedan donde estaban.
    public mutating func moveSessions(in branchId: UUID, fromOffsets source: IndexSet, toOffset destination: Int) {
        guard let ctx = branchContext(branchId) else { return }
        let before = ctx.branch.activeSessions.map(\.id)
        var after = before
        after.moveItems(fromOffsets: source, toOffset: destination)
        guard after != before else { return }
        guard ProjectTabs.hasManualOrder(ctx.project) else {
            updateBranch(branchId) { $0.moveActiveSessions(fromOffsets: source, toOffset: destination) }
            return
        }
        var project = ctx.project
        let moving = Set(source.filter { before.indices.contains($0) }.map { before[$0] })
        for (index, id) in after.enumerated() where moving.contains(id) && before[index] != id {
            let others = ProjectTabs.make(project).tabs.map(\.id).filter { $0 != id }
            // Si subió, justo antes de la que le sigue; si bajó, justo después de la anterior.
            let movedUp = (before.firstIndex(of: id) ?? 0) > index
            let neighbor = movedUp ? after[(index + 1)...].first { !moving.contains($0) } : after[..<index].last
            guard let neighbor, let place = others.firstIndex(of: neighbor) else { continue }
            project = ProjectTabs.moving(project, tab: id, to: movedUp ? place : place + 1)
        }
        updateProject(project.id) { $0 = project }
    }
}

extension Branch {
    /// Mueve sesiones visibles; las archivadas quedan al final.
    public mutating func moveActiveSessions(fromOffsets source: IndexSet, toOffset destination: Int) {
        var active = activeSessions
        active.moveItems(fromOffsets: source, toOffset: destination)
        sessions = active + archivedSessions
    }

    /// Siguiente nombre libre para una sesión nueva de un tipo ("Claude 3").
    public func nextSessionName(for kind: SessionKind) -> String {
        let names = Set(sessions.map(\.name))
        var n = sessions.filter { $0.kind == kind }.count + 1
        while names.contains("\(kind.defaultName) \(n)") { n += 1 }
        return "\(kind.defaultName) \(n)"
    }

    /// El de una sesión que da una segunda opinión: sin esto se llamaría como el pedido, igual en todas.
    public var nextSecondOpinionName: String {
        let names = Set(sessions.map(\.name)), base = String(localized: "Segunda opinión")
        var name = base, n = 2
        while names.contains(name) { name = "\(base) \(n)"; n += 1 }
        return name
    }
}

extension Project {
    /// La pestaña de al lado de una sesión: la siguiente, o la anterior si era la última.
    public func neighborSession(of id: UUID) -> UUID? {
        let tabs = ProjectTabs.make(self).tabs
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
        if index + 1 < tabs.count { return tabs[index + 1].id }
        if index > 0 { return tabs[index - 1].id }
        return nil
    }

    /// Sesión para abrir al elegir el proyecto: la última abierta, o la usada más recientemente.
    public func sessionToOpen(last: UUID?) -> UUID? {
        let sessions = activeSessions
        if let last, sessions.contains(where: { $0.id == last }) { return last }
        return sessions.max { $0.recency < $1.recency }?.id
    }

    /// Una rama en la carpeta principal solo está activa si es la que tiene checkout.
    public func isActive(_ branch: Branch, head: String?) -> Bool {
        branch.mode == .worktree || isScratch || head == branch.name
    }

    /// Rama por defecto: la que tiene checkout la carpeta principal, o la primera.
    public func mainBranch(head: String?) -> Branch? {
        branches.first { $0.mode == .main && $0.name == head } ?? branches.first
    }
}

// MARK: - Navegación con el teclado

/// Las pestañas de un proyecto (vista compacta y ⌘1…⌘9): cada sesión activa con su rama.
public enum ProjectTabs {
    public struct Tab: Identifiable, Equatable, Sendable {
        public let branch: Branch
        public let session: Session
        public var id: UUID { session.id }

        public init(branch: Branch, session: Session) {
            self.branch = branch
            self.session = session
        }
    }

    /// Las pestañas en orden y si hace falta mostrar la rama (cuando hay sesiones de más de una). Es el
    /// único lugar que decide el orden: rama por rama, o el que armaste a mano (`Session.tabOrder`).
    public static func make(_ project: Project) -> (tabs: [Tab], showBranch: Bool) {
        let tabs = inOrder(project.branches.flatMap { branch in branch.activeSessions.map { Tab(branch: branch, session: $0) } },
                           by: \.session.tabOrder)
        let branches = Set(tabs.map(\.branch.id))
        return (tabs, branches.count > 1)
    }

    /// Si ordenaste las pestañas a mano.
    public static func hasManualOrder(_ project: Project) -> Bool {
        project.allSessions.contains { $0.tabOrder != nil }
    }

    /// El proyecto con las pestañas otra vez rama por rama. Dentro de cada rama queda el orden que se veía.
    public static func byBranch(_ project: Project) -> Project {
        var result = project
        for b in result.branches.indices {
            result.branches[b].sessions = inOrder(result.branches[b].sessions, by: \.tabOrder)
            for s in result.branches[b].sessions.indices { result.branches[b].sessions[s].tabOrder = nil }
        }
        return result
    }

    /// El último número más 1. Nil si las pestañas siguen el orden de las ramas.
    static func nextOrder(in project: Project) -> Double? {
        project.allSessions.compactMap(\.tabOrder).max().map { $0 + 1 }
    }

    /// El proyecto con un número en cada sesión que no tiene. Siguen al último, así lo que se ve no cambia.
    /// Las archivadas también: al restaurarlas vuelven a su lugar.
    static func numbered(_ project: Project) -> Project {
        var result = project
        var next = nextOrder(in: project) ?? 0
        for b in result.branches.indices {
            for s in result.branches[b].sessions.indices where result.branches[b].sessions[s].tabOrder == nil {
                result.branches[b].sessions[s].tabOrder = next
                next += 1
            }
        }
        return result
    }

    /// El proyecto con la pestaña `id` en el lugar `index` (contado sin ella). Cambia solo su número;
    /// se numeran las demás únicamente la primera vez, o si entre sus vecinas ya no hay lugar.
    public static func moving(_ project: Project, tab id: UUID, to index: Int) -> Project {
        let tabs = make(project).tabs.map(\.id)
        guard let from = tabs.firstIndex(of: id) else { return project }
        let index = min(max(index, 0), tabs.count - 1)
        guard index != from else { return project }
        var result = numbered(project)
        let others = tabs.filter { $0 != id }
        // Entre todas, con las archivadas, que guardan su lugar: va pegada a la pestaña anterior, o en la punta.
        var all = inOrder(result.allSessions, by: \.tabOrder).map(\.id).filter { $0 != id }
        var orders = result.allSessions.reduce(into: [UUID: Double]()) { $0[$1.id] = $1.tabOrder }
        let place = switch index {
        case 0: 0
        case others.count: all.count
        default: (all.firstIndex(of: others[index - 1]) ?? 0) + 1
        }
        let order = between(place > 0 ? orders[all[place - 1]] : nil, place < all.count ? orders[all[place]] : nil)
        all.insert(id, at: place)
        if let order { orders[id] = order } else {
            for (index, id) in all.enumerated() { orders[id] = Double(index) }
        }
        for b in result.branches.indices {
            for s in result.branches[b].sessions.indices {
                result.branches[b].sessions[s].tabOrder = orders[result.branches[b].sessions[s].id]
            }
        }
        return result
    }

    /// Un número entre los de las vecinas, o nil si no hay lugar (los dos iguales, o demasiado juntos).
    private static func between(_ before: Double?, _ after: Double?) -> Double? {
        let order: Double = switch (before, after) {
        case let (before?, after?): before + (after - before) / 2
        case let (before?, nil): before + 1
        case let (nil, after?): after - 1
        case (nil, nil): 0
        }
        return (before.map { $0 < order } ?? true) && (after.map { order < $0 } ?? true) ? order : nil
    }

    /// Ordena por número de pestaña. Las que no tienen van al final, y las que empatan quedan como estaban.
    static func inOrder<T>(_ items: [T], by order: (T) -> Double?) -> [T] {
        guard items.contains(where: { order($0) != nil }) else { return items }
        return items.enumerated().sorted {
            let a = order($0.element) ?? .infinity, b = order($1.element) ?? .infinity
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
    }
}

/// Una sesión que puede estar esperándote (para «Siguiente que te espera», ⌘J).
public struct WaitingCandidate: Equatable, Sendable {
    public let sessionId: UUID
    /// Pidió permiso o una respuesta (estado «Necesita permiso»).
    public let needsPermission: Bool
    /// Terminó su turno mientras no la mirabas.
    public let unseen: Bool
    public let lastActivityAt: Date?

    public init(sessionId: UUID, needsPermission: Bool, unseen: Bool, lastActivityAt: Date?) {
        self.sessionId = sessionId
        self.needsPermission = needsPermission
        self.unseen = unseen
        self.lastActivityAt = lastActivityAt
    }
}

/// Decisiones de los atajos para moverse entre sesiones y proyectos.
public enum SessionNavigation {
    /// Las sesiones de un proyecto en el mismo orden que las pestañas (sin las archivadas).
    public static func orderedSessions(in project: Project) -> [Session] {
        ProjectTabs.make(project).tabs.map(\.session)
    }

    /// La sesión `delta` lugares más allá de `id`, dando la vuelta en los extremos. Si `id` no es
    /// una pestaña del proyecto (por ejemplo, estás en el Resumen), hacia adelante va a la primera
    /// y hacia atrás a la última.
    public static func adjacentSession(of id: UUID?, delta: Int, in project: Project) -> UUID? {
        adjacent(of: id, delta: delta, in: orderedSessions(in: project).map(\.id))
    }

    /// El proyecto `delta` lugares más allá de `id`, en el orden del sidebar y dando la vuelta.
    public static func adjacentProject(of id: UUID?, delta: Int, in projects: [Project]) -> UUID? {
        adjacent(of: id, delta: delta, in: projects.map(\.id))
    }

    /// La que más te necesita: primero las que piden permiso y después las que terminaron sin que
    /// las vieras; en cada grupo, la que espera hace más. `current` (la que estás mirando) se salta.
    public static func nextWaiting(candidates: [WaitingCandidate], excluding current: UUID? = nil) -> UUID? {
        let waiting = candidates.filter { ($0.needsPermission || $0.unseen) && $0.sessionId != current }
        return waiting.min { a, b in
            if a.needsPermission != b.needsPermission { return a.needsPermission }
            return (a.lastActivityAt ?? .distantPast) < (b.lastActivityAt ?? .distantPast)
        }?.sessionId
    }

    static func adjacent(of id: UUID?, delta: Int, in ids: [UUID]) -> UUID? {
        guard !ids.isEmpty else { return nil }
        guard let id, let index = ids.firstIndex(of: id) else {
            return delta >= 0 ? ids.first : ids.last
        }
        let count = ids.count
        return ids[((index + delta) % count + count) % count]
    }
}

extension String {
    /// Acorta por el medio con «…» para que entre en `max` caracteres ("feature/checkout-nuevo" →
    /// "feature…o-nuevo"). Así se ven el principio y el final, que suelen ser lo que distingue.
    public func middleTruncated(max: Int) -> String {
        guard count > max else { return self }
        guard max > 1 else { return max == 1 ? "…" : "" }
        let head = (max - 1) / 2
        return String(prefix(head)) + "…" + String(suffix(max - 1 - head))
    }
}

extension Array {
    /// Igual que `move(fromOffsets:toOffset:)` de SwiftUI, para usarlo fuera de las vistas.
    public mutating func moveItems(fromOffsets source: IndexSet, toOffset destination: Int) {
        let valid = source.filter { indices.contains($0) }
        let moving = valid.map { self[$0] }
        let target = destination - valid.filter { $0 < destination }.count
        for index in valid.sorted(by: >) { remove(at: index) }
        insert(contentsOf: moving, at: Swift.min(Swift.max(target, 0), count))
    }
}
