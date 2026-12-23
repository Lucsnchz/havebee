import Foundation

/// Un encargo: un pedido que un agente hace solo, en su propia rama y su propia copia del proyecto.
public struct Errand: Codable, Identifiable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        /// Todavía no empezó.
        case waiting
        /// Se está creando su rama, o preparándola.
        case preparing
        /// La sesión se está abriendo con el pedido.
        case launching
        case working
        /// Se pasó del tiempo y se le pidió que frene.
        case stopping
        /// Se cortó por algo pasajero: se reintenta en `until`.
        case retrying
        /// Llegó al límite de uso: sigue en `until`, si se sabe.
        case paused
        /// Pide permiso.
        case permission
        /// Te preguntó algo.
        case question
        case done
        case tooLong
        case failed
    }

    public let id: UUID
    public var projectId: UUID
    public var kind: SessionKind
    public var start: SessionStart
    /// De qué rama sale (nil: la principal).
    public var base: String?
    public internal(set) var phase = Phase.waiting
    public internal(set) var until: Date?
    /// Por qué no terminó, para mostrar.
    public internal(set) var note: String?
    /// La rama se elige antes de crearla: si Havebee se cae en el medio, al volver se la reconoce.
    public internal(set) var branchName: String?
    public internal(set) var sessionId: UUID?
    public internal(set) var startedAt: Date?
    public internal(set) var finishedAt: Date?
    /// El commit del que salió su rama, para saber qué cambió.
    public internal(set) var baseCommit: String?
    /// Lo que cambió, contado al terminar.
    public internal(set) var changes: BranchChanges.Count?
    /// Lo que dijo la que lo revisó, si el proyecto lo pide.
    public var review: ReviewResult?
    /// Cuánto trabajó, sin contar las pausas ni la Mac dormida.
    public internal(set) var worked: TimeInterval = 0
    var retries = 0
    var releases = 0
    var reopened = false
    /// Su último turno se cortó: aunque ya no figure nada pendiente, no terminó.
    public internal(set) var wasCut = false
    /// Cuánto hace que no se sabe nada de él, sin contar la Mac dormida.
    var quiet: TimeInterval = 0
    /// Recién se le escribió: lo que diga su estado puede ser de antes.
    var nudgedAt: Date?

    public init(id: UUID = UUID(), projectId: UUID, kind: SessionKind, start: SessionStart, base: String? = nil) {
        self.id = id
        self.projectId = projectId
        self.kind = kind
        self.start = start
        self.base = base
    }

    /// Mientras haya uno así no empieza otro.
    public var isBusy: Bool {
        switch phase {
        case .preparing, .launching, .working, .stopping, .retrying: true
        default: false
        }
    }

    /// Está en curso, o va a seguir cuando se libere el límite.
    public var canStop: Bool { isBusy || phase == .paused }

    /// Ya no va a cambiar solo.
    public var isOver: Bool { phase == .done || phase == .tooLong || phase == .failed }

    /// Te está esperando a vos.
    public var needsYou: Bool { phase == .permission || phase == .question }

    /// Lo que se le pide, en una línea.
    public var title: String { SessionTitle.from(prompt: start.prompt ?? "") ?? kind.defaultName }

    private enum CodingKeys: String, CodingKey {
        case id, projectId, kind, start, base, phase, until, note, branchName, sessionId, baseCommit, changes, review, startedAt, finishedAt, worked, retries, releases, reopened, wasCut
    }

    /// Una fase que esta versión no conoce queda como terminada a medias: nunca se vuelve a empezar sola.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        projectId = try c.decode(UUID.self, forKey: .projectId)
        kind = try c.decode(SessionKind.self, forKey: .kind)
        start = try c.decode(SessionStart.self, forKey: .start)
        base = try? c.decodeIfPresent(String.self, forKey: .base)
        phase = (try? c.decode(Phase.self, forKey: .phase)) ?? .failed
        until = try? c.decodeIfPresent(Date.self, forKey: .until)
        note = try? c.decodeIfPresent(String.self, forKey: .note)
        branchName = try? c.decodeIfPresent(String.self, forKey: .branchName)
        sessionId = try? c.decodeIfPresent(UUID.self, forKey: .sessionId)
        baseCommit = try? c.decodeIfPresent(String.self, forKey: .baseCommit)
        changes = try? c.decodeIfPresent(BranchChanges.Count.self, forKey: .changes)
        review = try? c.decodeIfPresent(ReviewResult.self, forKey: .review)
        startedAt = try? c.decodeIfPresent(Date.self, forKey: .startedAt)
        finishedAt = try? c.decodeIfPresent(Date.self, forKey: .finishedAt)
        worked = (try? c.decodeIfPresent(TimeInterval.self, forKey: .worked)) ?? 0
        retries = (try? c.decodeIfPresent(Int.self, forKey: .retries)) ?? 0
        releases = (try? c.decodeIfPresent(Int.self, forKey: .releases)) ?? 0
        reopened = (try? c.decodeIfPresent(Bool.self, forKey: .reopened)) ?? false
        wasCut = (try? c.decodeIfPresent(Bool.self, forKey: .wasCut)) ?? false
    }
}

/// Uno ilegible en una lista guardada no arrastra a los demás.
public struct Lossy<Value: Decodable>: Decodable {
    public let value: Value?
    public init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

/// Lo que se ve ahora de un encargo. Si hay que esperar y se sabe por qué (la están revisando), no se informa nada.
public enum ErrandSight: Equatable, Sendable {
    /// Su rama ya está, sin sesión todavía.
    case ready
    case working
    /// Terminó su turno; `question`: lo que te preguntó.
    case finished(question: String?)
    /// No va a seguir sin vos: pregunta algo al abrirse, o no se le pudo escribir.
    case stalled(String)
    /// La frenaste.
    case interrupted
    /// Quieta, sin decir que terminó: al despertar la Mac, por ejemplo. Puede seguir sola.
    case quiet
    case permission(String?)
    case paused(until: Date?)
    /// El límite se liberó y espera que le escriban.
    case released
    case failed(String, passing: Bool)
    /// El agente no está corriendo.
    case closed
    /// Quitaste la sesión o la rama.
    case gone
    /// No se pudo crear la rama, prepararla o abrir la sesión.
    case broken(String)
}
