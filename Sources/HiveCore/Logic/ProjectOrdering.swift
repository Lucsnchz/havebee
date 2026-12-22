import Foundation

/// El orden de los proyectos, el mismo en el riel de la vista compacta, en el árbol y en ⌃⌘1…⌃⌘9:
///
/// 1. Los fijados (clic derecho › «Fijar arriba»), estén activos o no.
/// 2. Los activos: con algo prendido (una sesión trabajando o esperándote, una Terminal con un
///    proceso, un comando corriendo) o con alguna sesión usada hoy. Abrir un proyecto no lo prende:
///    mirar una sesión la lanza, y si eso contara, el proyecto saltaría de grupo con el clic.
/// 3. Los apagados: sin nada prendido ni usado en el día.
/// 4. «Terminales», siempre al final.
///
/// Dentro de cada grupo manda el orden manual (el de la lista guardada), no el último uso: así un
/// proyecto no salta de lugar cada vez que lo tocás. Cuando cambiás el orden (arrastrando, con
/// «Subir» y «Bajar» o fijando), lo que se guarda como orden manual es el orden que se ve.
public struct ProjectOrdering: Sendable {
    /// En qué grupo cae un proyecto. Los casos están en el orden de la lista.
    public enum Group: Int, CaseIterable, Sendable {
        case pinned, active, idle, scratch
    }

    /// Un proyecto en su lugar de la lista.
    public struct Item: Identifiable, Equatable, Sendable {
        public let project: Project
        public let group: Group
        /// Tiene algo prendido o se usó hoy. Los que no (los apagados y los fijados sin actividad)
        /// se ven atenuados.
        public let isActive: Bool

        public var id: UUID { project.id }

        public init(project: Project, group: Group, isActive: Bool) {
            self.project = project
            self.group = group
            self.isActive = isActive
        }
    }

    /// «Ahora», para saber qué se usó hoy.
    public var now: Date
    /// El calendario (con su zona horaria) que dice dónde empieza y termina el día.
    public var calendar: Calendar
    /// Sesiones prendidas: con algo que mostrarte (trabajando, permiso, turno sin ver) o una Terminal
    /// con un proceso en primer plano. Un agente abierto y quieto no cuenta.
    public var liveSessions: Set<UUID>
    /// Proyectos con un comando corriendo (ej. `npm run dev`).
    public var busyProjects: Set<UUID>

    public init(now: Date, calendar: Calendar, liveSessions: Set<UUID> = [], busyProjects: Set<UUID> = []) {
        self.now = now
        self.calendar = calendar
        self.liveSessions = liveSessions
        self.busyProjects = busyProjects
    }

    // MARK: Grupos

    /// Si el proyecto tiene algo prendido o alguna sesión (no archivada) usada en el día de hoy.
    /// Una sesión prendida cuenta aunque se haya usado por última vez hace días. «Usada» es que le
    /// escribiste o que la creaste (`lastUsedAt`): que se haya lanzado hoy no alcanza.
    public func isActive(_ project: Project) -> Bool {
        if busyProjects.contains(project.id) { return true }
        return project.activeSessions.contains { session in
            liveSessions.contains(session.id) || calendar.isDate(session.lastUsedAt, inSameDayAs: now)
        }
    }

    public func group(of project: Project) -> Group {
        if project.isScratch { return .scratch }
        if project.pinned { return .pinned }
        return isActive(project) ? .active : .idle
    }

    /// Los proyectos en el orden en que se ven.
    public func arrange(_ projects: [Project]) -> [Item] {
        let items = projects.map { Item(project: $0, group: group(of: $0), isActive: isActive($0)) }
        return Group.allCases.flatMap { group in items.filter { $0.group == group } }
    }

    /// Los proyectos de cada grupo, en el orden en que se ven (uno por caso de `Group`).
    private func sections(_ projects: [Project]) -> [[Project]] {
        let items = arrange(projects)
        return Group.allCases.map { group in items.filter { $0.group == group }.map(\.project) }
    }

    // MARK: Cambios de orden

    /// Mueve proyectos dentro de su grupo (los índices son de la lista del grupo, como los da
    /// `onMove`). Devuelve la lista nueva: el orden que se ve, con el cambio. Un proyecto no cambia
    /// de grupo por moverlo.
    public func moving(_ projects: [Project], in group: Group, fromOffsets source: IndexSet, toOffset destination: Int) -> [Project] {
        var sections = sections(projects)
        sections[group.rawValue].moveItems(fromOffsets: source, toOffset: destination)
        return sections.flatMap { $0 }
    }

    /// Posición de un proyecto entre los de su grupo: (índice, cantidad).
    public func position(of id: UUID, in projects: [Project]) -> (index: Int, count: Int)? {
        for section in sections(projects) {
            if let index = section.firstIndex(where: { $0.id == id }) { return (index, section.count) }
        }
        return nil
    }

    /// Sube (-1) o baja (+1) un proyecto un lugar dentro de su grupo. nil si ya está en el borde.
    public func moving(_ projects: [Project], id: UUID, by delta: Int) -> [Project]? {
        guard let project = projects.first(where: { $0.id == id }), let (index, count) = position(of: id, in: projects) else {
            return nil
        }
        let target = index + delta
        guard target >= 0, target < count else { return nil }
        return moving(projects, in: group(of: project), fromOffsets: [index], toOffset: delta > 0 ? target + 1 : target)
    }

    /// Un lugar donde puede caer un proyecto que se arrastra en el riel: entre los fijados, y queda fijado, o en
    /// el grupo que le toca por su uso, y no.
    public struct Slot: Equatable, Sendable {
        public let pinned: Bool
        /// Entre los de ese grupo, contados sin él.
        public let index: Int

        public init(pinned: Bool, index: Int) {
            self.pinned = pinned
            self.index = index
        }
    }

    /// Los lugares donde puede caer, de arriba hacia abajo. «Terminales» no se mueve.
    public func slots(for id: UUID, in projects: [Project]) -> [Slot] {
        guard var project = projects.first(where: { $0.id == id }), !project.isScratch else { return [] }
        project.pinned = false
        let others = sections(projects.filter { $0.id != id })
        return (0...others[Group.pinned.rawValue].count).map { Slot(pinned: true, index: $0) }
            + (0...others[group(of: project).rawValue].count).map { Slot(pinned: false, index: $0) }
    }

    /// El lugar donde está ahora.
    public func slot(of id: UUID, in projects: [Project]) -> Slot? {
        guard let project = projects.first(where: { $0.id == id }), !project.isScratch,
              let (index, _) = position(of: id, in: projects) else { return nil }
        return Slot(pinned: project.pinned, index: index)
    }

    /// Pone un proyecto en un lugar de `slots`: lo fija, lo desfija o lo mueve dentro de su grupo. Entre activos y
    /// apagados no se cambia arrastrando: eso lo decide el uso.
    public func placing(_ projects: [Project], id: UUID, at slot: Slot) -> [Project] {
        guard var project = projects.first(where: { $0.id == id }), !project.isScratch else { return projects }
        project.pinned = slot.pinned
        var sections = sections(projects.filter { $0.id != id })
        let group = group(of: project).rawValue
        sections[group].insert(project, at: min(max(slot.index, 0), sections[group].count))
        return sections.flatMap { $0 }
    }

    /// Fija o desfija un proyecto. Al fijarlo queda último entre los fijados (justo arriba del
    /// divisor); al desfijarlo, primero de su grupo, pegado a donde estaba. «Terminales» no se fija.
    public func pinning(_ projects: [Project], id: UUID, pinned: Bool) -> [Project] {
        var visible = arrange(projects).map(\.project)
        guard let index = visible.firstIndex(where: { $0.id == id }), !visible[index].isScratch else { return projects }
        var project = visible.remove(at: index)
        project.pinned = pinned
        let boundary = visible.filter { $0.pinned && !$0.isScratch }.count
        visible.insert(project, at: boundary)
        return visible
    }
}
