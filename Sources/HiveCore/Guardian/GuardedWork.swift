import Foundation

/// Una terminal que sigue sin Havebee, como la muestra el ícono de la barra de menú.
public struct GuardedWork: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable { case working, waiting }
    /// El de la terminal en el guardián.
    public let id: UUID
    public let name: String
    public var state: State
    /// Al cortarlo hay que dejarlo guardar la conversación.
    public let isAgent: Bool

    public init(id: UUID, name: String, state: State, isAgent: Bool = true) {
        self.id = id
        self.name = name
        self.state = state
        self.isAgent = isAgent
    }

    /// «2 trabajando · 1 te espera».
    public static func summary(_ works: [GuardedWork]) -> String {
        let working = works.filter { $0.state == .working }.count
        let waiting = works.count - working
        var parts: [String] = []
        if working > 0 { parts.append(String(localized: "\(working) trabajando")) }
        if waiting > 0 { parts.append(waiting == 1 ? String(localized: "1 te espera") : String(localized: "\(waiting) te esperan")) }
        return parts.joined(separator: " · ")
    }

    /// De la nota que dejó Havebee, solo lo que hace falta acá.
    fileprivate struct Note: Decodable {
        struct Session: Decodable {
            let id: UUID
            let kind: SessionKind
            let status: SessionStatus?
            let backgroundAgents: Int?

            enum CodingKeys: CodingKey { case id, kind, status, backgroundAgents }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                id = try c.decode(UUID.self, forKey: .id)
                kind = try c.decode(SessionKind.self, forKey: .kind)
                status = try? c.decode(SessionStatus.self, forKey: .status)
                backgroundAgents = try? c.decode(Int.self, forKey: .backgroundAgents)
            }
        }
        struct Command: Decodable { let name: String? }
        let label: String?
        let session: Session?
        let command: Command?
    }
}

/// Mira qué sigue trabajando mientras Havebee no está. Les pregunta a los guardianes, y lee los avisos que dejan los
/// agentes sin consumirlos: son para Havebee cuando vuelva.
public final class GuardedWatch {
    private struct Agent {
        var status: SessionStatus
        var permission: PermissionRequestKey?
        var backgroundAgents: Int
    }

    private let trust: GuardianTrust
    private let running: () -> [@Sendable () throws -> Int32]
    private let events: URL
    private var agents: [UUID: Agent] = [:]
    /// Los avisos que ya se leyeron, por el nombre del archivo: puede haber miles.
    private var read: Set<String> = []

    public init(trust: GuardianTrust, running: @escaping () -> [@Sendable () throws -> Int32], events: URL) {
        self.trust = trust
        self.running = running
        self.events = events
    }

    /// Lo que está corriendo ahora. nil si alguno tarda en contestar: no se sabe.
    public func works() -> [GuardedWork]? {
        var sessions: [GuardianSession] = []
        for connect in running() {
            do {
                sessions += try GuardianConnection.sessions(of: connect, trust: trust, timeout: 1).filter { $0.ending == nil && $0.isClosing != true }
            } catch POSIXError.ETIMEDOUT {
                return nil
            } catch {} // Se fue recién, o no es de los nuestros.
        }
        let notes = sessions.map { session in session.note.flatMap { try? JSONDecoder().decode(GuardedWork.Note.self, from: $0) } }
        for (session, note) in zip(sessions, notes) where agents[session.id] == nil {
            guard let part = note?.session, part.kind.isAgent else { continue }
            agents[session.id] = Agent(status: part.status ?? .idle, backgroundAgents: part.backgroundAgents ?? 0)
        }
        applyEvents()
        return zip(sessions, notes).map { session, note in
            let state: GuardedWork.State = switch agents[session.id]?.status {
            case .working, .paused: .working
            case .some: .waiting
            // Un comando trabaja mientras corre; una terminal, mientras corra algo en ella.
            case nil: note?.session == nil || Self.runsSomething(session.pid) ? .working : .waiting
            }
            return GuardedWork(id: session.id, name: note?.label ?? note?.command?.name ?? note?.session?.kind.label ?? "", state: state,
                               isAgent: note?.session?.kind.isAgent ?? (note?.command == nil))
        }.sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
    }

    private func applyEvents() {
        for event in EventWatcher.pendingEvents(in: events, except: &read) {
            guard let launch = event.launchId, var agent = agents[launch] else { continue }
            let outcome = AgentEventInterpreter.interpret(event, status: agent.status, agentSessionId: nil, pendingPermission: agent.permission,
                                                          inBackground: agent.backgroundAgents > 0)
            if let count = outcome.backgroundAgents { agent.backgroundAgents = count }
            if let status = outcome.status { agent.status = status }
            if agent.status != .attention { agent.permission = nil } else if let request = outcome.permissionRequest { agent.permission = request }
            agents[launch] = agent
        }
    }

    /// Si el shell tiene algo en primer plano.
    private static func runsSomething(_ shell: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(shell, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return info.e_tpgid != 0 && info.e_tpgid != info.pbi_pgid
    }
}
