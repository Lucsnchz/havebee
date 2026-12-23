import Foundation

/// Una carrera: el mismo pedido a dos o tres IAs, cada una en su propia copia y todas desde el mismo commit.
public struct Race: Codable, Identifiable, Equatable, Sendable {
    /// Cómo salió la comprobación en la copia de una.
    public enum Check: String, Codable, Sendable { case passed, failed, stopped }

    public let id: UUID
    public private(set) var projectId: UUID
    public internal(set) var entries: [Errand]
    /// De qué rama salen (nil: la principal).
    public let base: String?
    /// El commit del que salen todas. Hasta que no se sabe, no empieza ninguna.
    public private(set) var baseCommit: String?
    /// El comando que se corre en cada copia cuando terminan todas.
    public let command: String?
    public private(set) var checks: [UUID: Check] = [:]
    /// Dónde se está corriendo ahora. No se guarda: si Havebee se cierra, se corre de nuevo.
    public private(set) var checking: UUID?
    public private(set) var chosen: UUID?
    public private(set) var endedAt: Date?
    private var lastStep: Date?

    public static let sizes = 2...3

    public init(id: UUID = UUID(), projectId: UUID, prompt: String, runners: [(kind: SessionKind, model: String?)], permissions: AgentPermissions?,
                base: String? = nil, command: String? = nil) {
        self.id = id
        self.projectId = projectId
        self.base = base
        let command = command?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.command = command?.isEmpty == false ? command : nil
        entries = runners.map { Errand(projectId: projectId, kind: $0.kind, start: SessionStart(prompt: prompt, model: $0.model, permissions: permissions)) }
    }

    private enum CodingKeys: String, CodingKey { case id, projectId, entries, base, baseCommit, command, checks, chosen, endedAt }

    public var title: String { entries.first?.title ?? "" }

    /// Todavía hay algo en marcha.
    public var isRunning: Bool { checking != nil || entries.contains { $0.isBusy || $0.phase == .waiting } }

    /// Las que no elegiste.
    public var others: [Errand] { others(than: chosen) }

    public func others(than id: UUID?) -> [Errand] { entries.filter { $0.id != id } }

    // MARK: - Lo que hacés vos

    /// Te quedás con una y las demás se frenan (nil: lo deshiciste).
    public mutating func choose(_ id: UUID?) {
        chosen = id
        checking = nil
        guard id != nil else { return }
        for index in entries.indices where entries[index].id != id && (entries[index].isBusy || entries[index].phase == .waiting) { entries[index].cancel() }
    }

    /// Vuelve a correr la comprobación de una: siguió trabajando, o la frenaste.
    public mutating func recheck(_ id: UUID) { checks[id] = nil }

    // MARK: - Lo que cuenta quien cumple las órdenes

    /// El proyecto cambió de id.
    public mutating func moved(to project: UUID) {
        projectId = project
        for index in entries.indices { entries[index].projectId = project }
    }

    /// No corre más comprobaciones: las que faltaban quedan como frenadas.
    public mutating func stopChecks() {
        checking = nil
        for errand in entries where errand.phase == .done && checks[errand.id] == nil { checks[errand.id] = .stopped }
    }

    /// Ya se sabe de qué commit salen.
    public mutating func starts(from commit: String) {
        baseCommit = commit
        for index in entries.indices { entries[index].base = commit }
    }

    public mutating func change(_ id: UUID, _ body: (inout Errand) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        body(&entries[index])
    }

    public mutating func checked(_ id: UUID, _ result: Check) {
        if checking == id { checking = nil }
        checks[id] = result
    }

    // MARK: - Un paso

    public mutating func step(now: Date, sights: [UUID: ErrandSight]) -> [ErrandOrder] {
        let elapsed = min(max(now.timeIntervalSince(lastStep ?? now), 0), 5)
        lastStep = now
        var orders: [ErrandOrder] = []
        // Estás ahí: si una se corta o se cierra, decidís vos.
        let rules = Errand.Rules(keepsGoing: false, revives: true)
        for index in entries.indices {
            guard let sight = sights[entries[index].id] else { continue }
            entries[index].advance(sight, elapsed: elapsed, now: now, rules: rules, orders: &orders)
        }
        guard baseCommit != nil, chosen == nil else { return orders }
        // Las copias se preparan de a una (git, Herd y la base de datos no quieren dos a la vez); trabajar, trabajan juntas.
        if !entries.contains(where: { $0.phase == .preparing }), let next = entries.firstIndex(where: { $0.phase == .waiting }) {
            entries[next].begin(now: now)
            orders.append(.prepare(entries[next].id))
        }
        guard !isRunning else { return orders }
        // Recién cuando nadie trabaja, y de a una: dos comprobaciones juntas pueden pisarse la base de datos de pruebas.
        if command != nil, let next = entries.first(where: { $0.phase == .done && checks[$0.id] == nil }) {
            checking = next.id
            orders.append(.check(next.id))
        } else if endedAt == nil, !entries.contains(where: { $0.phase == .paused }) {
            endedAt = now
            orders.append(.ended)
        }
        return orders
    }
}
