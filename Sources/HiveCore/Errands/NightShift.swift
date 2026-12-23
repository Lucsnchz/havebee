import Foundation

/// El trabajo de noche: una lista de encargos que se hacen de a uno. Acá están solo las reglas (qué sigue, cuándo
/// frenar); crear ramas, abrir sesiones y escribirles es cosa de quien cumple las `Order`.
public struct NightShift: Codable, Equatable, Sendable {
    public struct Settings: Codable, Equatable, Sendable {
        /// Con este porcentaje del límite semanal no empieza nada más.
        public var weeklyCap = 80
        /// Cuánto puede trabajar un encargo.
        public var maxHours = 2
        /// Si una IA llegó al límite, las que faltan empiezan con otra.
        public var switchesAgent = false
        public init() {}
    }

    public enum Order: Equatable, Sendable {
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
        case ended
    }

    /// Por qué no está empezando nada.
    public enum Hold: Equatable, Sendable {
        case battery
        case limit(until: Date)
    }

    /// Por qué terminó sin hacer todo.
    public enum Ending: String, Codable, Sendable { case weeklyCap, limit, unavailable }

    /// Lo que se sabe del uso de una IA.
    public struct Budget: Equatable, Sendable {
        public var weekly: Double?
        /// Llegó a un límite: cuándo se libera (`distantFuture` si no se sabe).
        public var blockedUntil: Date?

        public init(weekly: Double? = nil, blockedUntil: Date? = nil) {
            self.weekly = weekly
            self.blockedUntil = blockedUntil
        }

        public init(_ usage: UsageSnapshot?, now: Date) {
            let limits = usage?.activeLimits(now: now) ?? []
            weekly = limits.filter { ($0.windowMinutes ?? 0) >= 7 * 24 * 60 }.map(\.usedPercent).max()
            let full = limits.filter { $0.usedPercent >= 99 }
            blockedUntil = full.isEmpty ? nil : full.map { $0.resetsAt ?? .distantFuture }.max()
        }
    }

    /// Lo que hay alrededor en este momento.
    public struct World: Sendable {
        public var now: Date
        public var isPlugged: Bool
        public var sights: [UUID: ErrandSight]
        /// Las IAs que se pueden usar.
        public var budgets: [SessionKind: Budget]

        public init(now: Date, isPlugged: Bool = true, sights: [UUID: ErrandSight] = [:], budgets: [SessionKind: Budget]) {
            self.now = now
            self.isPlugged = isPlugged
            self.sights = sights
            self.budgets = budgets
        }
    }

    public var errands: [Errand] = []
    public var settings = Settings()
    /// Empieza los que faltan. Apagado, el que está en curso termina igual.
    public private(set) var isOn = false
    public private(set) var startedAt: Date?
    public private(set) var endedAt: Date?
    public private(set) var ending: Ending?
    /// El límite semanal usado al empezar y lo último que se supo, para contar cuánto se gastó.
    public private(set) var weeklyBefore: [SessionKind: Double] = [:]
    public private(set) var weeklyNow: [SessionKind: Double] = [:]
    public private(set) var hold: Hold?
    private var lastStep: Date?

    /// Las IAs que avisan cuándo terminan y cuándo piden permiso.
    public static let agents: [SessionKind] = [.claude, .codex, .grok]
    /// Hasta cuánto se espera a que se libere un límite: más tarde ya no es la misma noche.
    static let longestWait: TimeInterval = 12 * 3600
    static let retryWaits: [TimeInterval] = [300, 900]
    static let maxReleases = 5
    static let stopGrace: TimeInterval = 30
    static let nudgeGrace: TimeInterval = 60

    public init() {}

    private enum CodingKeys: String, CodingKey { case errands, settings, isOn, startedAt, endedAt, ending, weeklyBefore, weeklyNow }

    /// Un encargo ilegible no arrastra a los demás.
    public init(from decoder: Decoder) throws {
        struct Lossy: Decodable {
            let errand: Errand?
            init(from decoder: Decoder) throws { errand = try? Errand(from: decoder) }
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        errands = ((try? c.decode([Lossy].self, forKey: .errands)) ?? []).compactMap(\.errand)
        settings = (try? c.decode(Settings.self, forKey: .settings)) ?? Settings()
        isOn = (try? c.decode(Bool.self, forKey: .isOn)) ?? false
        startedAt = try? c.decodeIfPresent(Date.self, forKey: .startedAt)
        endedAt = try? c.decodeIfPresent(Date.self, forKey: .endedAt)
        ending = try? c.decodeIfPresent(Ending.self, forKey: .ending)
        weeklyBefore = (try? c.decodeIfPresent([SessionKind: Double].self, forKey: .weeklyBefore)) ?? [:]
        weeklyNow = (try? c.decodeIfPresent([SessionKind: Double].self, forKey: .weeklyNow)) ?? [:]
    }

    // MARK: - Lo que hacés vos

    public var waiting: [Errand] { errands.filter { $0.phase == .waiting } }
    public var isWorking: Bool { errands.contains(where: \.isBusy) }

    public mutating func begin(now: Date) {
        guard !isOn, errands.contains(where: { $0.phase == .waiting }) else { return }
        isOn = true
        startedAt = now
        endedAt = nil
        ending = nil
        weeklyBefore = [:]
        weeklyNow = [:]
        lastStep = nil
    }

    /// No empieza más. Lo que está en curso sigue: es una sesión como cualquier otra.
    public mutating func pause(now: Date) {
        guard isOn else { return }
        isOn = false
        hold = nil
        endedAt = now
    }

    // MARK: - Lo que cuenta quien cumple las órdenes

    public mutating func named(_ id: UUID, branch: String) { change(id) { $0.branchName = branch } }
    public mutating func opened(_ id: UUID, session: UUID, baseCommit: String? = nil) {
        change(id) {
            $0.sessionId = session
            $0.baseCommit = baseCommit
        }
    }

    public mutating func counted(_ id: UUID, _ changes: BranchChanges.Count) { change(id) { $0.changes = changes } }

    /// Saca de la lista los que ya terminaron. Sus ramas y sesiones quedan.
    public mutating func clearFinished() { errands.removeAll(where: \.isOver) }

    /// Al abrir Havebee. Uno que estaba creando su rama vuelve a la lista: su pedido no llegó a salir.
    public mutating func recover(branchExists: (Errand) -> Bool) {
        for index in errands.indices where errands[index].sessionId == nil {
            guard errands[index].phase == .preparing || errands[index].phase == .launching else { continue }
            errands[index].phase = branchExists(errands[index]) ? .preparing : .waiting
        }
    }

    private mutating func change(_ id: UUID, _ body: (inout Errand) -> Void) {
        guard let index = errands.firstIndex(where: { $0.id == id }) else { return }
        body(&errands[index])
    }

    // MARK: - Un paso

    /// Mira cómo va todo y dice qué hay que hacer. Se llama una vez por segundo, mientras la Mac esté despierta.
    public mutating func step(_ world: World) -> [Order] {
        // Dormida no pasa el tiempo.
        let elapsed = min(max(world.now.timeIntervalSince(lastStep ?? world.now), 0), 5)
        lastStep = world.now
        var orders: [Order] = []
        for index in errands.indices {
            guard let sight = world.sights[errands[index].id] else { continue }
            update(&errands[index], sight, elapsed: elapsed, now: world.now, orders: &orders)
        }
        guard isOn else { return orders }
        for (kind, budget) in world.budgets {
            guard let weekly = budget.weekly else { continue }
            if weeklyBefore[kind] == nil { weeklyBefore[kind] = weekly }
            weeklyNow[kind] = weekly
        }
        hold = nil
        if !isWorking { startNext(world, orders: &orders) }
        return orders
    }

    private func update(_ errand: inout Errand, _ sight: ErrandSight, elapsed: TimeInterval, now: Date, orders: inout [Order]) {
        guard errand.phase != .waiting, !errand.isOver else { return }
        func finish(_ phase: Errand.Phase, _ note: String? = nil) {
            errand.phase = phase
            errand.note = note
            errand.until = nil
            errand.finishedAt = now
        }
        func move(to phase: Errand.Phase, until: Date? = nil) {
            errand.phase = phase
            errand.note = nil
            errand.until = until
        }
        func nudge() {
            errand.nudgedAt = now
            move(to: .working)
            orders.append(.nudge(errand.id))
        }
        if sight == .gone { return finish(.failed, String(localized: "Quitaste su sesión")) }
        if case .broken(let why) = sight { return finish(.failed, why) }
        if sight == .ready {
            guard errand.phase == .preparing else { return }
            move(to: .launching)
            return orders.append(.launch(errand.id))
        }
        if errand.phase == .stopping {
            guard sight == .working, let until = errand.until else { return finish(.tooLong) }
            guard now >= until else { return }
            orders.append(.stop(errand.id))
            return finish(.tooLong)
        }
        if sight != .working, let nudged = errand.nudgedAt {
            guard now.timeIntervalSince(nudged) >= Self.nudgeGrace else { return }
        }
        errand.nudgedAt = nil
        switch sight {
        case .working:
            if errand.phase != .working { move(to: .working) }
            errand.worked += elapsed
            guard errand.worked >= TimeInterval(settings.maxHours) * 3600 else { return }
            move(to: .stopping, until: now.addingTimeInterval(Self.stopGrace))
            orders.append(.interrupt(errand.id))
        case .finished(let question?):
            move(to: .question)
            errand.note = question
        case .finished(nil): finish(.done)
        case .stalled(let text):
            move(to: .question)
            errand.note = text
        case .permission(let text):
            move(to: .permission)
            errand.note = text
        case .paused(let until):
            move(to: .paused, until: until)
        case .released:
            guard isOn, errand.releases < Self.maxReleases else {
                move(to: .question)
                errand.note = String(localized: "El límite ya se liberó: escribile para seguir.")
                return
            }
            errand.releases += 1
            nudge()
        case .failed(let text, let passing):
            if errand.phase == .retrying, let until = errand.until {
                guard isOn else { return finish(.failed, text) }
                if now >= until { nudge() }
            } else if isOn, passing, errand.retries < Self.retryWaits.count {
                move(to: .retrying, until: now.addingTimeInterval(Self.retryWaits[errand.retries]))
                errand.retries += 1
            } else {
                finish(.failed, text)
            }
        case .closed:
            // Ya te estaba esperando: sigue ahí para cuando la abras.
            guard !errand.needsYou else { return }
            guard isOn, !errand.reopened else {
                move(to: .question)
                errand.note = String(localized: "Se cerró a mitad de la tarea")
                return
            }
            errand.reopened = true
            move(to: .launching)
            orders.append(.reopen(errand.id))
        case .ready, .gone, .broken: break
        }
    }

    private mutating func startNext(_ world: World, orders: inout [Order]) {
        let now = world.now
        var limits: [Date] = errands.filter { $0.phase == .paused }.compactMap(\.until)
        var isCapped = false, isBlocked = false
        for index in errands.indices where errands[index].phase == .waiting {
            let own = errands[index].kind
            for kind in settings.switchesAgent ? [own] + Self.agents.filter({ $0 != own }) : [own] {
                guard let budget = world.budgets[kind] else { continue }
                if let weekly = budget.weekly, weekly >= Double(settings.weeklyCap) {
                    isCapped = true
                    continue
                }
                // Con una en pausa se espera, también recién liberado: esa sigue primero.
                let isPaused = errands.contains { $0.phase == .paused && $0.kind == kind }
                if isPaused || budget.blockedUntil.map({ $0 > now }) == true {
                    isBlocked = true
                    if let until = budget.blockedUntil { limits.append(until) }
                    continue
                }
                guard world.isPlugged else {
                    hold = .battery
                    return
                }
                if kind != own {
                    errands[index].start = errands[index].start.moving(to: kind) ?? SessionStart()
                    errands[index].kind = kind
                }
                errands[index].phase = .preparing
                errands[index].startedAt = now
                orders.append(.prepare(errands[index].id))
                return
            }
        }
        // Nada para empezar ahora. ¿Vale la pena esperar?
        if let soonest = limits.filter({ $0 > now }).min(), soonest.timeIntervalSince(now) <= Self.longestWait {
            hold = .limit(until: soonest)
            return
        }
        // Recién liberado: el agente sigue solo en un momento.
        if errands.contains(where: { $0.phase == .paused && $0.until != nil }) { return }
        isOn = false
        endedAt = now
        ending = waiting.isEmpty ? nil : isBlocked ? .limit : isCapped ? .weeklyCap : .unavailable
        orders.append(.ended)
    }
}
