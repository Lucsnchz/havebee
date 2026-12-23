import Foundation

/// Lo que hay que hacer con un encargo. Lo cumple el store: acá solo se decide.
public enum ErrandOrder: Equatable, Sendable {
    /// Crear la rama del encargo.
    case prepare(UUID)
    /// Abrir la sesión con el pedido.
    case launch(UUID)
    /// Volver a abrir la que se cerró, para que siga.
    case reopen(UUID)
    /// Escribirle que siga.
    case nudge(UUID)
    /// Frenar el turno (Esc).
    case interrupt(UUID)
    /// No frenó: cerrar la sesión. La conversación queda.
    case stop(UUID)
    /// Correr la comprobación en su copia.
    case check(UUID)
    /// Terminaron todos.
    case ended
}

extension Errand {
    /// Hasta dónde se lo lleva sin vos.
    struct Rules {
        /// Si se corta, llega al límite o se cierra, sigue solo.
        var keepsGoing: Bool
        /// Cuánto puede trabajar.
        var maxWork: TimeInterval?
        /// Uno que no terminó vuelve a estar en curso si le escribís.
        var revives = false
    }

    /// Las IAs que avisan cuándo terminan y cuándo piden permiso.
    public static let agents: [SessionKind] = [.claude, .codex, .grok]
    static let retryWaits: [TimeInterval] = [300, 900]
    static let maxReleases = 5
    static let stopGrace: TimeInterval = 30
    static let nudgeGrace: TimeInterval = 60

    // MARK: - Lo que cuenta quien cumple las órdenes

    public mutating func named(_ branch: String) { branchName = branch }

    public mutating func opened(session: UUID, baseCommit: String? = nil) {
        sessionId = session
        self.baseCommit = baseCommit
    }

    public mutating func counted(_ changes: BranchChanges.Count) { self.changes = changes }

    /// Lo frenaste, o no se puede empezar.
    public mutating func cancel(_ why: String = String(localized: "La frenaste")) {
        guard !isOver else { return }
        phase = .failed
        note = why
        until = nil
    }

    /// Al abrir Havebee. Uno que estaba creando su rama vuelve a la lista: su pedido no llegó a salir.
    public mutating func recover(branchExists: Bool) {
        guard sessionId == nil, phase == .preparing || phase == .launching else { return }
        phase = branchExists ? .preparing : .waiting
    }

    // MARK: - Un paso

    mutating func begin(now: Date) {
        phase = .preparing
        startedAt = now
    }

    /// Avanza con lo que se ve de él.
    mutating func advance(_ sight: ErrandSight, elapsed: TimeInterval, now: Date, rules: Rules, orders: inout [ErrandOrder]) {
        guard phase != .waiting, !isOver || (rules.revives && phase == .failed && sight == .working) else { return }
        func finish(_ phase: Phase, _ note: String? = nil) {
            self.phase = phase
            self.note = note
            until = nil
            finishedAt = now
        }
        func move(to phase: Phase, until: Date? = nil, _ note: String? = nil) {
            self.phase = phase
            self.note = note
            self.until = until
        }
        func nudge() {
            nudgedAt = now
            move(to: .working)
            orders.append(.nudge(id))
        }
        if sight == .gone { return finish(.failed, String(localized: "Quitaste su sesión")) }
        if case .broken(let why) = sight { return finish(.failed, why) }
        if sight == .ready {
            guard phase == .preparing else { return }
            move(to: .launching)
            return orders.append(.launch(id))
        }
        if phase == .stopping {
            guard sight == .working, let until else { return finish(.tooLong) }
            guard now >= until else { return }
            orders.append(.stop(id))
            return finish(.tooLong)
        }
        if sight != .working, let nudgedAt {
            guard now.timeIntervalSince(nudgedAt) >= Self.nudgeGrace else { return }
        }
        nudgedAt = nil
        switch sight {
        case .working:
            if phase != .working { move(to: .working) }
            worked += elapsed
            guard let maxWork = rules.maxWork, worked >= maxWork else { return }
            move(to: .stopping, until: now.addingTimeInterval(Self.stopGrace))
            orders.append(.interrupt(id))
        case .finished(let question?): move(to: .question, question)
        case .finished(nil): finish(.done)
        case .stalled(let text): move(to: .question, text)
        case .permission(let text): move(to: .permission, text)
        case .paused(let until): move(to: .paused, until: until)
        case .released:
            guard rules.keepsGoing, releases < Self.maxReleases else {
                return move(to: .question, String(localized: "El límite ya se liberó: escribile para seguir."))
            }
            releases += 1
            nudge()
        case .failed(let text, let passing):
            if phase == .retrying, let until {
                guard rules.keepsGoing else { return finish(.failed, text) }
                if now >= until { nudge() }
            } else if rules.keepsGoing, passing, retries < Self.retryWaits.count {
                move(to: .retrying, until: now.addingTimeInterval(Self.retryWaits[retries]))
                retries += 1
            } else {
                finish(.failed, text)
            }
        case .closed:
            // Ya te estaba esperando: sigue ahí para cuando la abras.
            guard !needsYou else { return }
            guard rules.keepsGoing, !reopened else { return move(to: .question, String(localized: "Se cerró a mitad de la tarea")) }
            reopened = true
            move(to: .launching)
            orders.append(.reopen(id))
        case .ready, .gone, .broken: break
        }
    }
}
