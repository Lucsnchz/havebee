import Foundation

/// El trabajo de noche: una lista de encargos que se hacen de a uno. Acá están solo las reglas (qué sigue, cuándo
/// frenar); crear ramas, abrir sesiones y escribirles es cosa de quien cumple las `ErrandOrder`.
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

    /// Por qué no está empezando nada.
    public enum Hold: Equatable, Sendable {
        case battery
        /// nil: no se sabe cuándo se libera.
        case limit(until: Date?)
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
        /// Se está creando una rama, quizás de una que frenaste o de una carrera: git no quiere dos a la vez.
        public var isBranching: Bool
        public var sights: [UUID: ErrandSight]
        /// Las IAs que se pueden usar.
        public var budgets: [SessionKind: Budget]

        public init(now: Date, isPlugged: Bool = true, isBranching: Bool = false, sights: [UUID: ErrandSight] = [:], budgets: [SessionKind: Budget]) {
            self.now = now
            self.isPlugged = isPlugged
            self.isBranching = isBranching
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

    /// Hasta cuánto se espera a que se libere un límite: más tarde ya no es la misma noche.
    static let longestWait: TimeInterval = 12 * 3600

    public init() {}

    private enum CodingKeys: String, CodingKey { case errands, settings, isOn, startedAt, endedAt, ending, weeklyBefore, weeklyNow }

    /// Un encargo ilegible no arrastra a los demás.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        errands = ((try? c.decode([Lossy<Errand>].self, forKey: .errands)) ?? []).compactMap(\.value)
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

    public mutating func change(_ id: UUID, _ body: (inout Errand) -> Void) {
        guard let index = errands.firstIndex(where: { $0.id == id }) else { return }
        body(&errands[index])
    }

    /// Saca de la lista los que ya terminaron. Sus ramas y sesiones quedan.
    public mutating func clearFinished() { errands.removeAll(where: \.isOver) }

    // MARK: - Un paso

    /// Mira cómo va todo y dice qué hay que hacer. Se llama una vez por segundo, mientras la Mac esté despierta.
    public mutating func step(_ world: World) -> [ErrandOrder] {
        // Dormida no pasa el tiempo.
        let elapsed = min(max(world.now.timeIntervalSince(lastStep ?? world.now), 0), 5)
        lastStep = world.now
        var orders: [ErrandOrder] = []
        // Pausado, la que está en curso es una sesión como cualquier otra: no se la frena.
        var rules = Errand.Rules(keepsGoing: isOn, maxWork: isOn ? TimeInterval(settings.maxHours) * 3600 : nil)
        for index in errands.indices {
            guard let sight = world.sights[errands[index].id] else { continue }
            rules.mayNudge = !errands.contains { $0.isBusy && $0.id != errands[index].id }
            errands[index].advance(sight, elapsed: elapsed, now: world.now, rules: rules, orders: &orders)
        }
        guard isOn else { return orders }
        for (kind, budget) in world.budgets {
            guard let weekly = budget.weekly else { continue }
            if weeklyBefore[kind] == nil { weeklyBefore[kind] = weekly }
            weeklyNow[kind] = weekly
        }
        hold = nil
        if !isWorking, !world.isBranching { startNext(world, orders: &orders) }
        return orders
    }

    private mutating func startNext(_ world: World, orders: inout [ErrandOrder]) {
        let now = world.now
        // Recién liberada: esa sigue primero, sola en un momento o cuando se le escriba.
        if errands.contains(where: { $0.phase == .paused && $0.until.map { $0 <= now } == true }) { return }
        var limits: [Date] = errands.filter { $0.phase == .paused }.compactMap(\.until)
        var isCapped = false, isBlocked = false
        for index in errands.indices where errands[index].phase == .waiting {
            let own = errands[index].kind
            for kind in settings.switchesAgent ? [own] + Errand.agents.filter({ $0 != own }) : [own] {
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
                errands[index].begin(now: now)
                orders.append(.prepare(errands[index].id))
                return
            }
        }
        // Nada para empezar ahora. ¿Vale la pena esperar?
        if let soonest = limits.filter({ $0 > now }).min(), soonest.timeIntervalSince(now) <= Self.longestWait {
            hold = .limit(until: soonest)
            return
        }
        // La hora puede llegar un rato después del corte: sin saberla se espera lo mismo, contado desde el principio.
        let isUnknown = limits.contains(.distantFuture) || errands.contains { $0.phase == .paused && $0.until == nil }
        if isUnknown, now.timeIntervalSince(startedAt ?? .distantPast) < Self.longestWait {
            hold = .limit(until: nil)
            return
        }
        isOn = false
        endedAt = now
        ending = waiting.isEmpty ? nil : isBlocked ? .limit : isCapped ? .weeklyCap : .unavailable
        orders.append(.ended)
    }
}
