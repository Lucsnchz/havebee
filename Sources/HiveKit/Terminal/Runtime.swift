import AppKit
import HiveCore
import Observation

/// Estado vivo de una sesión: su terminal y lo que está haciendo el agente.
@Observable @MainActor
public final class SessionRuntime {
    public let sessionId: UUID
    public let kind: SessionKind
    public internal(set) var status: SessionStatus = .dormant
    /// Terminó o pidió algo mientras no la estabas mirando.
    public internal(set) var unseen = false { didSet { if !unseen { news = nil } } }
    /// Qué pasó mientras no la mirabas, si el estado no lo dice. Vale hasta que la ves.
    var news: SessionNews?
    /// Lo único sin ver es un pedido de permiso: si se resuelve solo, ya no queda nada que ver.
    @ObservationIgnored var unseenByPermission = false
    public internal(set) var title = ""
    var terminal: HiveTerminalView?
    /// Lo que pide el agente si espera tu permiso, por qué se cortó o se cerró y qué hacer, hasta cuándo
    /// está en pausa o cómo seguir cuando se liberó el límite (nil si no hay nada que explicar).
    public var notice: String? { status.needsYou || status == .paused ? statusNotice : nil }
    var statusNotice: String?
    /// Se cortó por algo que suele pasar solo (ver `AgentEventOutcome.mayPass`).
    @ObservationIgnored var mayPass = false
    /// Lo que hay que contar de ella donde se la ve sin abrirla: lo que pide, por qué se cortó o qué pasó.
    var headline: String? { notice ?? (status == .working ? nil : news?.text) }
    /// El permiso que muestra la tarjeta del Inicio.
    var permissionOffer: PermissionOffer? { status == .attention ? permissionOffers.first : nil }
    /// La herramienta que pidió permiso, mientras siga en «Necesita permiso». Si pidieron varias, la última.
    var pendingPermission: PermissionRequestKey?
    /// Todo lo que está frenado esperándote, en el orden en que llegó (ver `trackWaiting`).
    var waitingPermissions: [WaitingPermission] = []
    /// Los permisos que se pueden contestar desde el Inicio, primero el que espera hace más.
    var permissionOffers: [PermissionOffer] = []
    /// Cuántos pedidos esperan, también los que se contestan solo en la terminal.
    var permissionCount: Int {
        permissionOffers.count + waitingPermissions.count { waiting in !permissionOffers.contains { $0.key == waiting.key } }
    }
    /// Por qué el que pide ahora ya no se puede contestar desde ahí.
    var permissionNote: PermissionNote?
    /// Mientras esté «En pausa»: hasta cuándo, y cuántos segundos lleva con la Mac despierta (en
    /// total y desde que se liberó el límite).
    @ObservationIgnored var pause: UsagePause?
    @ObservationIgnored var pauseTicks = 0
    @ObservationIgnored var releasedTicks = 0
    /// Ya se avisó que no va a seguir sola.
    @ObservationIgnored var pauseTold = false
    /// Se está armando su lanzamiento (búsquedas en disco fuera del hilo principal).
    public internal(set) var isLaunching = false
    public internal(set) var isSwitchingAgent = false
    /// La quisiste retomar de fondo y no está su conversación: abrirla empieza una nueva.
    var lostConversation = false
    /// En una Terminal, lo que está corriendo («npm run dev»), para la pestaña. Solo en memoria: puede decir
    /// en qué trabajás, así que no se guarda ni viaja con la cuenta.
    public internal(set) var runningCommand: String?
    /// El proceso que se cortaría al cerrar una Terminal, con el nombre que dice su pestaña («npm run dev») o, si
    /// todavía no lo tiene, el suyo («node»). "" si no se sabe; nil si no corre nada.
    var runningJob: String? {
        guard !kind.isAgent, let job = terminal?.foregroundJob else { return nil }
        return runningCommand ?? job
    }
    /// Lo que estaba en primer plano la última vez que se miró.
    @ObservationIgnored var foreground: ForegroundCommand?
    /// Si lo que corre es largo y termina sin que lo mires, se avisa.
    @ObservationIgnored var longCommand = LongCommandRule()
    /// En una Terminal, cuándo tocaste la última tecla.
    @ObservationIgnored var lastKey = Date.distantPast
    /// Y cuándo le pediste al programa que termine (Ctrl+C, Ctrl+D o Ctrl+\).
    @ObservationIgnored var lastInterrupt = Date.distantPast
    /// Error reconocido al arrancar Codex; el borrador recuperado se guarda en la sesión.
    var startupFailure: CodexStartupFailure?
    @ObservationIgnored var launchId = UUID()
    /// Lo último que se le anotó al guardián (ver `updateNotes`).
    @ObservationIgnored var lastNote: TerminalNote?
    /// La detuviste: los hooks que llegan mientras termina el proceso no lo deshacen.
    @ObservationIgnored var isStopping = false
    /// Esc/Ctrl+C cancelan la continuación hasta un nuevo envío explícito; pueden llegar hooks tardíos.
    @ObservationIgnored var manuallyInterrupted = false
    /// Cuándo dijo que terminó su último turno. nil si trabaja, o si dejó de trabajar sin decirlo: se quedó quieto
    /// (al despertar la Mac, todos), lo frenaste, se cortó o se le liberó el límite.
    @ObservationIgnored var turnEndedAt: Date?
    /// Lo frenaste vos. Codex lo cuenta con su señal.
    var wasInterrupted: Bool { status == .waiting && turnEndedAt == nil && (manuallyInterrupted || turnSignal == .idle) }
    /// Lo último que dijo Codex de su turno con la señal de la terminal (ver `AgentSignal`).
    @ObservationIgnored var turnSignal: AgentSignal.State?
    /// El aviso de un turno de Codex que terminó mientras su señal dice que sigue (ver `HeldTurnEnd`).
    @ObservationIgnored var heldTurn: HeldTurnEnd?
    /// Cuándo le contestaste a Codex frenado, hasta que diga que siguió (ver `tickAnswered`).
    @ObservationIgnored var answeredAt: Date?
    /// Se lanzó de fondo con un pedido y no la abriste: avisar cuando el agente lo reciba.
    @ObservationIgnored var announcesStart = false
    /// Si le pediste que se cierre desde la terminal (/exit, Ctrl+C): ese cierre no es una caída.
    @ObservationIgnored var closeRequest = AgentCloseRequest()

    /// Apretaste Enter en esta ejecución. Codex cuenta lo que le pediste recién al terminar.
    @ObservationIgnored var wroteHere = false
    /// Lo que tecleaste y todavía no mandaste.
    @ObservationIgnored var draft = PromptDraft()

    @ObservationIgnored var events: TerminalEvents?
    /// Último momento en que la terminal recibió salida (para la regla del silencio).
    @ObservationIgnored var lastOutput = Date.distantPast
    /// Desde cuándo figura trabajando (para la regla del silencio y para mostrar cuánto lleva).
    @ObservationIgnored var workingSince: Date?
    /// Recibimos al menos un evento del agente (hooks / notify) en esta ejecución.
    @ObservationIgnored var hooksSeen = false
    /// El agente ya avisó algo, por sus hooks o con su señal: lo que pregunta al arrancar (si confiás en la carpeta,
    /// si aceptás un MCP nuevo) quedó atrás.
    var hasSpoken: Bool { hooksSeen || turnSignal != nil }
    /// Subagentes o workflows que siguen trabajando después de que el agente principal terminó su
    /// turno. Mientras haya, la sesión figura trabajando aunque la terminal esté quieta.
    public internal(set) var backgroundAgents = 0
    /// Comandos en segundo plano (tests, un build, un servidor) que seguían corriendo cuando el agente
    /// terminó su turno. La sesión te toca a vos, pero queda pendiente por si se corta.
    @ObservationIgnored var backgroundCommands = 0
    /// Último evento del agente o de sus subagentes (para soltar el «segundo plano» si se cortan).
    @ObservationIgnored var lastEventAt = Date.distantPast
    /// Lo que contaron sus hooks, y lo que se ve de eso (ver `refreshActivity`).
    @ObservationIgnored var activity = AgentActivity()
    var activityText: String?
    @ObservationIgnored var activityShownAt = Date.distantPast
    /// La carpeta que informó el agente en su último evento (nil hasta el primero de cada ejecución).
    public internal(set) var workingDirectory: String?

    init(sessionId: UUID, kind: SessionKind) {
        self.sessionId = sessionId
        self.kind = kind
    }

    public var isRunning: Bool {
        !status.isExited && terminal != nil
    }

    /// Qué está haciendo, mientras trabaja. nil si no se sabe: Codex y Gemini solo dicen que trabajan.
    public var doing: String? {
        guard status == .working else { return nil }
        guard backgroundAgents == 0 else {
            return backgroundAgents == 1 ? String(localized: "Espera una tarea en segundo plano") : String(localized: "Espera \(backgroundAgents) tareas en segundo plano")
        }
        return activityText
    }
}

/// Cómo terminó un comando largo de una Terminal, o que la rama que estabas esperando ya está lista.
struct SessionNews: Codable, Equatable {
    let text: String
    let date: Date
    var failed = false
}

/// Avisos de una terminal (cambio de título, señales del programa y fin del proceso) hacia quien la
/// usa: una sesión o un comando. La terminal la guarda como delegado débil: el dueño tiene que retenerla.
@MainActor
final class TerminalEvents: HiveTerminalDelegate {
    let onTitle: (String) -> Void
    let onSignal: (HiveTerminalView, AgentSignal) -> Void
    let onExit: (HiveTerminalView, Int32?) -> Void

    init(onTitle: @escaping (String) -> Void = { _ in }, onSignal: @escaping (HiveTerminalView, AgentSignal) -> Void = { _, _ in },
         onExit: @escaping (HiveTerminalView, Int32?) -> Void) {
        self.onTitle = onTitle
        self.onSignal = onSignal
        self.onExit = onExit
    }

    func terminalTitleChanged(_ terminal: HiveTerminalView, title: String) { onTitle(title) }

    func terminalProgramSignaled(_ terminal: HiveTerminalView, signal: AgentSignal) { onSignal(terminal, signal) }

    func terminalProcessTerminated(_ terminal: HiveTerminalView, exitCode: Int32?) { onExit(terminal, exitCode) }
}

/// Un comando del proyecto corriendo (ej. `npm run dev`), con su propia terminal.
@Observable @MainActor
public final class CommandRun: Identifiable {
    public let id = UUID()
    /// Cambian si el proyecto se junta con el mismo de otra computadora (ver `ProjectSync.adopt`).
    public internal(set) var projectId: UUID
    public internal(set) var branchId: UUID
    public internal(set) var branchName: String
    public internal(set) var commandId: UUID
    public internal(set) var name: String
    public internal(set) var command: String
    public internal(set) var directory: String
    /// Variables de entorno extra (para los scripts, ej. HIVE_BRANCH).
    let extraEnvironment: [String: String]
    /// Un script suelto (`runScript`), sin comando guardado en el proyecto.
    public let isScript: Bool
    var terminal: HiveTerminalView?
    public internal(set) var running = false
    public internal(set) var exitCode: Int32?
    public internal(set) var startedAt = Date()
    /// Lo detuviste vos: que no termine bien no es ninguna novedad.
    @ObservationIgnored var stopRequested = false
    @ObservationIgnored var lastNote: TerminalNote?
    @ObservationIgnored var events: TerminalEvents?

    init(projectId: UUID, branchId: UUID, branchName: String, commandId: UUID, name: String, command: String, directory: String,
         extraEnvironment: [String: String] = [:], isScript: Bool = false) {
        self.extraEnvironment = extraEnvironment
        self.isScript = isScript
        self.projectId = projectId
        self.branchId = branchId
        self.branchName = branchName
        self.commandId = commandId
        self.name = name
        self.command = command
        self.directory = directory
    }
}
