import AppKit
import HiveCore
import Observation

/// Estado de la app y coordinador de sus acciones. Las decisiones viven en HiveCore (funciones
/// puras); el store las aplica y maneja los efectos (git, procesos, archivos, avisos) a través
/// de `AppEnvironment`, que en los tests se reemplaza.
@Observable @MainActor
public final class AppStore {
    public static let shared = AppStore(environment: .live())

    public internal(set) var projects: [Project] = [] {
        didSet { dropBrokenPairs() }
    }
    /// Lo elegido en el sidebar o el riel. Observation avisa de un cambio antes de guardarlo, y si el
    /// aviso le llega a SwiftUI en medio de una actualización (la acción de un botón), redibuja ahí
    /// mismo y lee la selección anterior: las pestañas y la terminal se quedaban en el proyecto
    /// anterior mientras el riel marcaba el nuevo. Por eso leerla también lee `navigationVersion`,
    /// que sube recién con el valor nuevo guardado y vuelve a avisar a quien la leyó.
    public internal(set) var selection: SidebarItem? {
        get { _ = navigationVersion; return storedSelection }
        set { storedSelection = newValue; navigationVersion &+= 1 }
    }
    private var storedSelection: SidebarItem?
    /// Las dos sesiones que se ven una al lado de la otra en cada proyecto (ver `openPair`). Leerlas también lee
    /// `navigationVersion`: al elegir una sesión pueden cambiar junto con la selección, en un solo aviso.
    var pairs: [UUID: SessionPair] {
        get { _ = navigationVersion; return storedPairs }
        set { storedPairs = newValue; navigationVersion &+= 1 }
    }
    @ObservationIgnored private var storedPairs: [UUID: SessionPair] = [:]
    /// El último panel que cerraste en cada proyecto: ⌘D lo vuelve a abrir igual.
    @ObservationIgnored var closedPairs: [UUID: SessionPair] = [:]
    /// Si en la ventana entran los dos paneles. Si no, se ve solo el que tiene el teclado (lo dice la vista).
    var pairFits = true
    /// Sube con cada cambio de selección y al volver a elegir lo que ya estaba elegido, que así
    /// redibuja todo lo que depende de ella.
    private(set) var navigationVersion = 0
    /// La sesión cuya terminal tiene que tomar el foco apenas se vea: la pide una acción explícita
    /// (⌘K, ⌘J, una pestaña, el aviso, una sesión nueva o ⏎ en el sidebar). Recorrer el sidebar con
    /// las flechas no la pide, así la próxima flecha no le llega al agente.
    public internal(set) var focusTerminalRequest: UUID?
    var expanded: Set<UUID> = []
    /// Estado de git por carpeta (carpeta principal de cada proyecto y cada worktree).
    var dirStatus: [String: GitStatus] = [:]
    /// Rama que tiene hoy la carpeta principal de cada proyecto ("" si HEAD está desacoplado).
    var mainHeads: [UUID: String] = [:] {
        didSet { keptHeads = keptHeads.filter { $0.value.covers(mainHeads[$0.value.projectId]) } }
    }
    /// Las ramas en las que elegiste «Dejar así» cuando la carpeta principal se fue a otra (ver
    /// `movedHead`). Vale hasta que pase a otra rama o vuelva a la de la sesión.
    var keptHeads: [UUID: KeptHead] = [:]
    /// Proyectos cuya rama git no pudo decir en la última lectura (ver `gitProblem`).
    var gitProblems: [UUID: GitProblem] = [:]
    /// Los problemas que cerraste en la franja: no vuelven a aparecer hasta que se arreglen o cambien.
    var hiddenGitProblems: Set<GitProblem> = []
    /// Carpetas de worktrees que ya no existen (se borraron o movieron por fuera de Hive).
    public internal(set) var missingWorktrees: Set<String> = []
    /// Ramas cuyo worktree se está borrando: mientras tanto sus sesiones no se vuelven a lanzar (lo
    /// harían dentro de la carpeta que git está por borrar).
    public internal(set) var removingBranches: Set<UUID> = []
    public internal(set) var runtimes: [UUID: SessionRuntime] = [:]
    var lastSessionByProject: [UUID: UUID] = [:]
    /// Sube cada vez que se agrega algo al historial de una sesión (para refrescar el panel).
    var historyVersions: [UUID: Int] = [:]
    /// Sube cada vez que Hive escribe un .mcp.json (para refrescar la lista).
    var mcpVersion = 0
    /// Comandos del proyecto corriendo (en la esquina de la ventana).
    public internal(set) var commandRuns: [CommandRun] = []
    var preparationRuns: [UUID: UUID] = [:]
    /// El trabajo de noche (ver `AppStore+Night`).
    var night = NightShift()
    /// La hoja con la lista.
    var showsNight = false
    var races: [Race] = []
    /// La hoja de una carrera, o la de una nueva.
    var raceTarget: RaceTarget?
    @ObservationIgnored var afterErrandSheet: (() -> Void)?
    /// Las revisiones, por la sesión que se revisa (ver `Review`). La última queda hasta tu próximo pedido.
    var reviews: [UUID: Review] = [:]
    /// Cómo estaban los archivos cuando empezó el pedido en curso, y el que se está revisando.
    @ObservationIgnored var reviewMarks: [UUID: Task<FolderMark?, Never>] = [:]
    @ObservationIgnored var openReviewMarks: [UUID: Task<FolderMark?, Never>] = [:]
    /// El aviso de que terminó, mientras la revisan.
    @ObservationIgnored var reviewNotices: [UUID: String] = [:]
    /// En qué comando se comprueba cada una.
    @ObservationIgnored var raceChecks: [UUID: UUID] = [:]
    @ObservationIgnored var errandReports: [UUID: ErrandSight] = [:]
    /// Los encargos cuya rama se está creando ahora.
    @ObservationIgnored var errandBranches: Set<UUID> = []
    @ObservationIgnored var errandTicks = 0
    /// Lo último que se supo del uso de cada cuenta.
    @ObservationIgnored var lastUsage: [SessionKind: UsageSnapshot] = [:]
    /// Mientras se pone al día con lo que pasó sin Havebee: lo último que avisaría cada sesión (ver `catchUp`).
    @ObservationIgnored var heldNotifications: [UUID: (body: String, status: SessionStatus, label: String?)]?
    var repositoryBranches: [UUID: RepositoryBranches] = [:]
    /// Las ramas de cada proyecto que ya están en la principal, según lo último que se leyó.
    var mergedBranches: [UUID: MergedBranches] = [:]
    /// Los proyectos donde se está leyendo eso, y si hay que volver a leer al terminar.
    @ObservationIgnored var mergedReads: [UUID: Bool] = [:]
    /// Los comentarios sin mandar de cada carpeta (ver `diffReview`).
    @ObservationIgnored var diffReviews: [String: DiffReview] = [:]
    /// Publicar o traer en curso, por rama (ver `runRemoteOperation`).
    public internal(set) var remoteOperations: [UUID: RemoteOperation] = [:]
    /// Sube cuando cambia el día: lo de ayer deja de contar como «usado hoy» y el orden de los
    /// proyectos se recalcula solo (ver `visibleProjects`).
    var dayStamp = 0
    /// Los proyectos del menú Ir (⌃⌘1…⌃⌘9), en el orden en que se ven. Es una copia de
    /// `visibleProjects` que cambia solo cuando cambian el orden o los nombres (ver `trackMenuProjects`).
    public internal(set) var menuProjects: [MenuProject] = []
    /// Las reglas del orden mientras tenés el puntero sobre el riel o el árbol (ver `holdProjectOrder`).
    var heldOrdering: ProjectOrdering?
    /// El orden que se veía antes de que cambiara solo, y hasta cuándo lo siguen ⌃⌘1…⌃⌘9 (ver `shortcutProjects`).
    @ObservationIgnored var previousOrder: (ids: [UUID], until: Date)?
    /// Lo último que decidiste vos del orden, para saber si el próximo cambio fue solo.
    @ObservationIgnored var lastManualOrder: ManualProjectOrder?

    // Diálogos y hojas abiertas.
    /// Alertas en cola: se muestran de a una y en orden.
    public internal(set) var alerts: [AppAlert] = []
    /// La alerta visible. Asignar una la encola (no pisa la que se está mostrando); asignar nil
    /// cierra la visible y deja ver la siguiente.
    public var alert: AppAlert? {
        get { alerts.first }
        set {
            if let newValue {
                // La misma alerta dos veces seguidas (ej. un error que se repite) se muestra una sola vez.
                guard !alerts.contains(where: { $0.title == newValue.title && $0.message == newValue.message }) else { return }
                alerts.append(newValue)
            } else if !alerts.isEmpty {
                alerts.removeFirst()
            }
        }
    }
    public var pendingCheckout: PendingCheckout?
    public var pendingRemoval: PendingRemoval?
    public var rename: RenameRequest?
    public var renameText = ""
    public var newBranchTarget: NewBranchTarget?
    public var newSessionTarget: NewSessionTarget?
    public var customizeTarget: CustomizeTarget?
    public var commandEditor: CommandEditorTarget?
    public var mcpEditor: MCPEditorTarget?
    public var diffTarget: DiffTarget?
    /// Lo último que se puede deshacer, o un aviso corto (vence a los `undoWindow` segundos).
    public internal(set) var undoAction: UndoAction?
    public var showSwitcher = false
    /// «Seguir en otra Mac»: la hoja abierta, lo que llegó de la otra Mac y cómo va lo que está pasando.
    public var handoffSheet: HandoffSheet?
    public internal(set) var incomingHandoffs: [HandoffPackage] = []
    public internal(set) var handoffProgress: HandoffProgress?
    /// La cuenta de Havebee en esta computadora.
    public let account: AccountModel
    /// Los proyectos de la cuenta que no están en esta computadora («No está en esta computadora»).
    public internal(set) var awayProjects: [AwayProject] = []
    /// Se está clonando uno de esos proyectos (su id).
    public internal(set) var cloningAway: Set<UUID> = []
    /// La cuenta de Havebee está sincronizando: el camino por iCloud de la pieza A se oculta (D-S1).
    public internal(set) var accountSyncActive = false
    /// «Seguir acá» de las sesiones que viven en otra computadora: en qué va cada una.
    public internal(set) var following: [UUID: FollowPhase] = [:]
    @ObservationIgnored var accountSync: AccountSync?
    /// Paquetes que dejaste para después en esta ejecución («Ahora no»).
    @ObservationIgnored var dismissedHandoffs: Set<UUID> = []
    @ObservationIgnored var lastHandoffScan = Date.distantPast
    /// Sesiones que se están guardando para otro dispositivo: mientras tanto no se vuelven a lanzar.
    @ObservationIgnored var sendingAway: Set<UUID> = []
    /// Lo que estás contestando desde el Inicio.
    let homeReplies: HomeReplies
    /// Las sesiones con pedido que esperan un checkout, una por rama (y por charla, si es una segunda opinión). Si
    /// no se hace, la hoja vuelve con lo escrito.
    @ObservationIgnored var heldSessions: [NewSessionTarget] = []
    /// Lo que aparece escrito en ⌘K al abrirlo («?validación» desde el panel de historial). Vuelve a
    /// quedar vacío al cerrarlo.
    public var switcherQuery = ""
    public var dockExpanded = false
    public var dockRunId: UUID?

    @ObservationIgnored let environment: AppEnvironment
    @ObservationIgnored let stateStore: StateStore
    @ObservationIgnored let history: HistoryStore
    @ObservationIgnored var loginPATH: String?
    @ObservationIgnored var saveWork: DispatchWorkItem?
    @ObservationIgnored var watcher: EventWatcher?
    /// Donde esperan los permisos que se pueden contestar desde el Inicio (nil si está apagado).
    @ObservationIgnored var permissionDesk: PermissionDesk?
    /// No se pudo escuchar: no se insiste hasta que lo apagues y lo prendas.
    @ObservationIgnored var permissionDeskFailed = false
    /// Cola serie donde el watcher lee los eventos de los agentes (fuera del hilo principal).
    nonisolated static let eventsQueue = DispatchQueue(label: "hive.events", qos: .userInitiated)
    @ObservationIgnored var timers: [Timer] = []
    @ObservationIgnored var dayObserver: NSObjectProtocol?
    @ObservationIgnored var refreshTask: Task<Void, Never>?
    /// Llegó un pedido de revisión mientras otra corría: al terminar se hace otra pasada, la más amplia pedida.
    @ObservationIgnored var refreshPending: GitRefreshScope?
    /// Lo de git que cambió desde que se leyó, según los avisos de macOS (ver `GitStaleness`).
    @ObservationIgnored var staleGit = GitStaleness()
    /// Última revisión de git que leyó todo, haya cambiado o no.
    @ObservationIgnored var lastFullGitRefresh = Date.distantPast
    /// Sube con cada cambio de git que hace Hive (checkout, proyecto o rama nuevos, rama quitada).
    /// Una revisión que empezó antes descarta las ramas actuales que leyó, porque pueden ser viejas.
    @ObservationIgnored var gitGeneration = 0
    /// Cambios de git de Hive en curso (checkout, rama nueva). Mientras dura uno, git ya puede estar en
    /// la rama nueva sin que Hive lo sepa: una revisión que termina en ese momento tampoco aplica lo leído.
    @ObservationIgnored var gitOperations = 0
    /// Repos cuya rama actual ya leyó git en esta ejecución. La que viene del estado guardado puede
    /// estar vieja (si cambiaste de rama con Hive cerrado): hasta confirmarla no se lanza nada ahí.
    @ObservationIgnored var confirmedHeads: Set<UUID> = []
    /// Proyectos donde git falló dos veces seguidas: lo que abrís ahí arranca con la última rama conocida
    /// en lugar de esperar a git.
    @ObservationIgnored var stuckHeads: Set<UUID> = []
    /// Sesiones que abriste antes de confirmar la rama de su carpeta: las lanza la revisión de git.
    @ObservationIgnored var awaitingHead: Set<UUID> = []
    /// Las que todavía no se pueden lanzar: su guardián no dijo si las tiene, o las está cerrando (ver `returnToGuarded`).
    @ObservationIgnored var awaitingGuardian: Set<UUID> = []
    /// Alguno no contestó: puede tener cualquier sesión, y lo que avisaron mientras tanto no se puede tirar.
    @ObservationIgnored var hasSilentGuardian = false
    @ObservationIgnored var hasStarted = false
    /// Las que volvieron y terminaron antes de que se leyera lo que avisaron mientras tanto. nil si no hay nada que leer.
    @ObservationIgnored var heldExits: [@MainActor () -> Void]?
    /// El último lanzamiento de Codex o Gemini en cada carpeta: el siguiente espera a que anote su conversación.
    @ObservationIgnored var conversationSearches: [String: Task<Void, Never>] = [:]
    /// Las que pediste retomar desde el Inicio y todavía no arrancaron, en orden (ver `resumeInterrupted`).
    var resuming: [UUID] = []
    @ObservationIgnored var resumeTask: Task<Void, Never>?
    /// Última revisión de git hecha con la app en segundo plano.
    @ObservationIgnored var lastBackgroundRefresh = Date.distantPast
    /// Sesiones y comandos a los que ya avisamos que su carpeta no existe (para no repetirlo).
    @ObservationIgnored var warnedMissing: Set<UUID> = []
    /// Programas de los que ya se dijo cómo seleccionar (ver `explainSelection`).
    @ObservationIgnored var explainedSelection: Set<String> = []
    /// El estado guardado existe pero no se pudo leer: no se guarda nada para no pisarlo.
    @ObservationIgnored var persistenceBlocked = false
    /// El último guardado falló (y ya se avisó).
    @ObservationIgnored var saveFailed = false
    @ObservationIgnored var isShuttingDown = false
    /// Quienes esperan que termine el proceso de una terminal (ver `waitForExit`).
    @ObservationIgnored var exitWaiters: [ObjectIdentifier: [CheckedContinuation<Void, Never>]] = [:]
    /// Cuánto se espera el script de cierre de un worktree antes de borrarlo igual.
    @ObservationIgnored var archiveTimeout: TimeInterval = 120
    /// El undo de la ventana, donde se registra lo que se puede deshacer con ⌘Z (los tests ponen uno propio).
    @ObservationIgnored var windowUndoManager: () -> UndoManager? = { NSApp?.keyWindow?.undoManager }
    /// Dónde quedó registrado el último deshacer.
    @ObservationIgnored weak var registeredUndoManager: UndoManager?

    /// Carga el estado guardado. No arranca nada: eso lo hace `start()`.
    public init(environment: AppEnvironment) {
        self.environment = environment
        account = AccountModel(environment: environment.account)
        stateStore = StateStore(file: environment.paths.stateFile)
        history = HistoryStore(directory: environment.paths.historyDir)
        homeReplies = HomeReplies(defaults: environment.defaults, currentEvent: environment.currentEvent)
        loginPATH = environment.cachedLoginPATH
        load()
        loadNight()
        loadRaces()
        trackMenuProjects()
        account.onPhaseChange = { [weak self] phase in self?.accountPhaseChanged(phase) }
    }

    /// Empieza a leer lo que avisan los agentes. Lo de lanzamientos que ya no corren se borra.
    func watchEvents() {
        // Los archivos de eventos se leen y se borran en una cola propia; al hilo principal solo se
        // salta para procesarlos, en el mismo orden en que llegaron.
        let openedAt = Date()
        watcher = EventWatcher(directory: environment.paths.eventsDir, queue: Self.eventsQueue,
                               requiresAcknowledgement: true) { [weak self] events in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.isShuttingDown else { return }
                    let isOld = { (event: HiveEvent) in event.date.map { $0 < openedAt } == true }
                    if events.contains(where: isOld) { self.catchUp(on: events.filter(isOld)) }
                    self.handle(events.filter { !isOld($0) })
                    // Si falló el guardado, el hook de fin/permiso sigue en disco para el próximo arranque.
                    if !self.saveFailed && !self.persistenceBlocked { self.watcher?.acknowledge(events) }
                }
            }
        }
        watcher?.start(keeping: Set(runtimes.values.filter(\.isRunning).map(\.launchId)))
        if heldExits != nil {
            // Lo que contaron mientras Havebee no estaba, antes de dar por terminada a ninguna.
            Self.eventsQueue.async { [weak self, watcher] in
                watcher?.drain()
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.releaseExits() } }
            }
        }
    }

    /// Arranca lo que corre en segundo plano: eventos de los agentes, avisos, revisión de git.
    public func start() {
        do {
            try EventBridge.install(paths: environment.paths)
        } catch {
            alert = AppAlert(title: String(localized: "No pude instalar el puente de eventos de los agentes"),
                             message: String(localized: "No vas a ver sus estados (trabajando, tu turno, necesita permiso).\n\n\(error.localizedDescription)"))
        }
        let resolve = environment.resolveLoginPATH
        Task { [weak self] in
            guard let path = await Task.detached(priority: .utility, operation: { resolve() }).value else { return }
            self?.loginPATH = path
            self?.environment.storeLoginPATH(path)
        }
        // Lo que se eliminó del historial hace más de 30 días se borra de verdad.
        let history = self.history
        Task.detached(priority: .background) { history.purge() }
        if !hasSilentGuardian { watchEvents() }
        hasStarted = true
        updateBadge()
        syncPermissionDesk()
        environment.notifier.onOpen = { [weak self] id in self?.openFromNotification(id) }
        environment.notifier.setup()
        timers.append(Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.periodicGitRefresh() }
        })
        observeDayChanges()
        // La rama de cada carpeta principal se cargó del estado guardado: primero se confirma sola (es
        // rápido y así arranca enseguida la sesión abierta) y después viene la revisión completa.
        Task { [weak self] in await self?.confirmSavedHeads() }
        refreshGit()
        checkIncomingHandoffs()
        // Con la cuenta lista, arranca la sincronización (ver `accountPhaseChanged`).
        if environment.account.isAvailable { Task { [weak self] in await self?.account.load() } }
    }

    public var git: GitClient { environment.git }

    // MARK: - Consultas

    /// Los repos, sin el proyecto «Terminales».
    public var repoProjects: [Project] { projects.repos }
    public var scratchProject: Project? { projects.scratch }

    /// Abre ⌘K, con una búsqueda ya escrita si se pasa (por ejemplo, en el historial de todas las sesiones).
    public func openSwitcher(query: String = "") {
        switcherQuery = query
        showSwitcher = true
    }

    public func project(_ id: UUID) -> Project? { projects.project(id) }
    public func branchContext(_ id: UUID) -> (project: Project, branch: Branch)? { projects.branchContext(id) }
    public func sessionContext(_ id: UUID) -> (project: Project, branch: Branch, session: Session)? { projects.sessionContext(id) }

    public func isActive(_ branch: Branch, in project: Project) -> Bool {
        project.isActive(branch, head: mainHeads[project.id])
    }

    public func gitStatus(for branch: Branch, in project: Project) -> GitStatus? {
        isActive(branch, in: project) ? dirStatus[project.directory(for: branch)] : nil
    }

    public func mainHead(of projectId: UUID) -> String { mainHeads[projectId] ?? "" }

    /// Dónde trabaja el agente de una sesión, si se fue de su rama (ver `AgentDrift`). Solo mientras
    /// corre: una sesión dormida no está trabajando en ningún lado.
    public func agentDrift(_ sessionId: UUID) -> AgentDrift? {
        guard let ctx = sessionContext(sessionId), let rt = runtimes[sessionId], rt.isRunning else { return nil }
        return AgentDrift.of(ctx.branch, in: ctx.project, cwd: rt.workingDirectory, head: mainHeads[ctx.project.id])
    }

    /// El estado de git de la carpeta donde trabaja el agente.
    public func gitStatus(for drift: AgentDrift) -> GitStatus? { dirStatus[drift.directory] }

    /// El worktree de la rama ya no está en disco.
    public func isMissing(_ branch: Branch) -> Bool {
        guard branch.mode == .worktree, let path = branch.worktreePath else { return false }
        return missingWorktrees.contains(path)
    }

    /// Revisa que exista la carpeta donde se va a lanzar algo. Si no está, avisa una sola vez por
    /// sesión o comando (`warnKey`), no cada vez que se vuelve a mirar.
    func folderExists(_ dir: String, project: Project, branch: Branch, warnKey: UUID, warns: Bool = true) -> Bool {
        guard !FileManager.default.fileExists(atPath: dir) else {
            warnedMissing.remove(warnKey)
            return true
        }
        if branch.mode == .worktree { missingWorktrees.insert(dir) }
        if warns, warnedMissing.insert(warnKey).inserted {
            // Un worktree es de su rama; la carpeta principal es la del proyecto entero.
            alert = branch.mode == .worktree
                ? AppAlert(title: String(localized: "No encuentro la carpeta de «\(branch.name)»"),
                           message: String(localized: "\(dir)\n\nSe borró o se movió por fuera de Havebee. Si ya no la usás, quitá la rama de Havebee."))
                : AppAlert(title: String(localized: "No encuentro la carpeta de «\(project.name)»"),
                           message: String(localized: "\(dir)\n\nSe borró o se movió por fuera de Havebee. Si ya no lo usás, quitá el proyecto de Havebee."))
        }
        return false
    }

    public var workingCount: Int { runtimes.values.filter { $0.status == .working }.count }
    public var runningCommandsCount: Int { commandRuns.filter(\.running).count }
    public var currentProjectId: UUID? { projects.projectId(of: selection) }

    public func activity(of sessions: [Session]) -> Activity {
        var activity = Activity()
        for session in sessions {
            guard let rt = runtimes[session.id] else { continue }
            if rt.status == .attention { activity.attention += 1 }
            else if rt.unseen, rt.status.isFailure { activity.failed += 1 }
            else if rt.unseen { activity.pending += 1 }
            else if rt.status == .working { activity.working += 1 }
        }
        return activity
    }

    public func activity(of project: Project) -> Activity { activity(of: project.activeSessions) }

    public func logos(in path: String) -> [String] { environment.logos(path) }

    public func mcpSuggestions(for project: Project, existing: [MCPServer]) -> [MCPCatalog.Item] {
        MCPCatalog.suggestions(projectPath: project.path, home: environment.home, existing: existing)
    }

    public func mcpGlobals(for project: Project) -> [MCPConfig.GlobalGroup] {
        MCPConfig.globals(projectPath: project.path, home: environment.home, codexHome: environment.agents.codexHome)
    }

    // MARK: - Selección y sidebar

    public func select(_ item: SidebarItem?) {
        guard item != selection else {
            navigationVersion &+= 1
            return
        }
        var pairs = pairs
        if case .session(let id)? = item, let project = sessionContext(id)?.project {
            pairs[project.id] = pairSeating(id, in: project)
            lastSessionByProject[project.id] = id
        }
        navigate(to: item, pairs: pairs)
    }

    /// Cambia lo elegido y los pares en un solo aviso: con dos, la vista mostraría un instante la sesión nueva
    /// sola, a todo el ancho, y su agente redibujaría la pantalla dos veces.
    func navigate(to item: SidebarItem?, pairs: [UUID: SessionPair]) {
        // Quien se entere de este cambio todavía lee lo anterior, las dos cosas (ver `selection`).
        storedSelection = item
        storedPairs = pairs
        navigationVersion &+= 1
        scheduleSave()
    }

    /// Abre un proyecto en su última sesión activa (o en la más reciente, o en su resumen).
    public func openProject(_ id: UUID) {
        guard let project = project(id) else { return }
        if let session = project.sessionToOpen(last: lastSessionByProject[id]) {
            select(.session(session))
        } else {
            select(.project(id))
        }
    }

    public func isExpanded(_ id: UUID) -> Bool { expanded.contains(id) }

    public func setExpanded(_ id: UUID, _ value: Bool) {
        if value { expanded.insert(id) } else { expanded.remove(id) }
        scheduleSave()
    }

    /// Se llama cuando una sesión aparece en pantalla: la marca como vista y la lanza si dormía.
    public func activate(_ id: UUID) {
        guard let ctx = sessionContext(id), let rt = runtimes[id] else { return }
        markSeen(rt)
        rt.announcesStart = false
        withdrawPermissions(rt, .seen)
        // La que está en tu otro dispositivo no se abre acá (ver «Retomar acá igual»), ni la que vive en
        // otra computadora de la cuenta.
        guard rt.status == .dormant && isActive(ctx.branch, in: ctx.project), ctx.session.sentAway == nil,
              ctx.session.elsewhere == nil else { return }
        guard headConfirmed(ctx.branch, in: ctx.project) || stuckHeads.contains(ctx.project.id) else {
            // Recién abierta la app, la rama de la carpeta principal es la guardada: si cambió con
            // Hive cerrado, el agente arrancaría en otra rama. La lanza la revisión cuando la confirme.
            awaitingHead.insert(id)
            return
        }
        launch(id)
    }

    /// Si git ya confirmó qué rama tiene la carpeta donde corre esta rama (un worktree es siempre suyo).
    func headConfirmed(_ branch: Branch, in project: Project) -> Bool {
        branch.mode == .worktree || project.isScratch || confirmedHeads.contains(project.id)
    }

    public func appBecameActive() {
        for id in shownSessions {
            guard let rt = runtimes[id] else { continue }
            markSeen(rt)
            withdrawPermissions(rt, .seen)
        }
        refreshGitChanges()
        checkIncomingHandoffs()
        syncSoon()
    }

    func markSeen(_ rt: SessionRuntime) {
        if rt.unseen { rt.unseen = false }
        rt.unseenByPermission = false
        environment.notifier.clear(rt.sessionId)
        updateBadge()
    }

    func openFromNotification(_ id: UUID) {
        if id == Self.accountNotificationId {
            openAccountSettings()
            return
        }
        if id == Self.nightNotificationId || id == Self.raceNotificationId {
            NSApp?.activate(ignoringOtherApps: true)
            select(nil)
            return
        }
        if id == Self.usageNotificationId {
            NSApp?.activate(ignoringOtherApps: true)
            return
        }
        if let ctx = branchContext(id) {
            NSApp?.activate(ignoringOtherApps: true)
            expanded.insert(ctx.project.id)
            select(.branch(id))
            // Si la preparación falló, con lo que dijo a la vista.
            if ctx.branch.setupCommand != nil, let runId = preparationRuns[id] { showRun(runId) }
            return
        }
        guard let ctx = sessionContext(id) else { return }
        NSApp?.activate(ignoringOtherApps: true)
        expanded.formUnion([ctx.project.id, ctx.branch.id])
        select(.session(id))
        requestTerminalFocus(id)
        activate(id)
    }

    /// Pide que la terminal de la sesión tome el foco cuando se muestre (ver `focusTerminalRequest`).
    public func requestTerminalFocus(_ id: UUID) {
        focusTerminalRequest = id
    }

    /// La vista de la sesión ya le dio el foco (o no pudo): el pedido se cumplió.
    func consumeTerminalFocus(_ id: UUID) {
        if focusTerminalRequest == id { focusTerminalRequest = nil }
    }

    /// Si la tenés a la vista con la app adelante, tenga o no el teclado: no hace falta avisarte.
    func isOnScreen(_ id: UUID) -> Bool {
        environment.isAppActive() && shownSessions.contains(id)
    }

    /// Si estás en esa rama o en una de sus sesiones (la del teclado), con la app adelante.
    func isViewing(_ branch: Branch) -> Bool {
        guard environment.isAppActive() else { return false }
        return selection == .branch(branch.id) || branch.sessions.contains { selection == .session($0.id) }
    }

    // MARK: - Diálogos y deshacer

    /// Cuánto dura la oferta de deshacer.
    static let undoWindow: TimeInterval = 6

    /// Ofrece deshacer algo durante unos segundos, con la cápsula y con ⌘Z (el undo de la ventana).
    func offerUndo(_ message: String, undo: @escaping () -> Void) {
        let once = UndoOnce()
        let action = UndoAction(message: message, expiresAt: environment.now().addingTimeInterval(Self.undoWindow)) {
            once.run(undo)
        }
        undoAction = action
        let id = action.id
        if let manager = windowUndoManager() {
            manager.registerUndo(withTarget: self) { store in
                MainActor.assumeIsolated {
                    if store.undoAction?.id == id { store.undoAction = nil }
                    once.run(undo)
                }
            }
            manager.setActionName(message)
            registeredUndoManager = manager
        }
        dismissAfterWindow(id)
    }

    /// Un aviso corto en la cápsula de abajo, sin «Deshacer» (se va solo como el deshacer).
    func showNotice(_ message: String) {
        let notice = UndoAction(message: message, expiresAt: environment.now().addingTimeInterval(Self.undoWindow), undo: nil)
        undoAction = notice
        dismissAfterWindow(notice.id)
    }

    private func dismissAfterWindow(_ id: UUID) {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.undoWindow * 1_000_000_000))
            if self?.undoAction?.id == id { self?.undoAction = nil }
        }
    }

    /// Deshace lo que ofrece la cápsula.
    public func performUndo() {
        guard let action = undoAction else { return }
        undoAction = nil
        guard let undo = action.undo else { return }
        undo()
        // Ya está deshecho: que Edición › Deshacer (⌘Z) no siga ofreciéndolo sin hacer nada.
        if let manager = registeredUndoManager, manager.groupingLevel == 0, manager.canUndo,
           manager.undoActionName == action.message {
            manager.undo()
        }
    }

    /// Cierra la cápsula sin deshacer.
    public func dismissUndo() {
        undoAction = nil
    }

    /// Cierra una alerta puntual (la que se estaba mostrando), aunque ya haya otras en la cola.
    public func dismissAlert(_ id: UUID) {
        alerts.removeAll { $0.id == id }
    }

    // MARK: - Apariencia y orden

    public func updateAppearance(projectId: UUID, name: String, color: TintColor, icon: ProjectIcon) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        projects.updateProject(projectId) { p in
            if !trimmed.isEmpty { p.name = trimmed }
            p.color = color
            p.icon = icon
        }
        scheduleSave()
        refreshCarets(projectId)
    }

    public func setColor(_ color: TintColor, project projectId: UUID) {
        projects.updateProject(projectId) { $0.color = color }
        scheduleSave()
        refreshCarets(projectId)
    }

    public func setColor(_ color: TintColor?, branch branchId: UUID) {
        projects.updateBranch(branchId) { $0.color = color }
        scheduleSave()
    }

    func refreshCarets(_ projectId: UUID) {
        guard let p = project(projectId) else { return }
        for s in p.allSessions { runtimes[s.id]?.terminal?.caretColor = p.tint.nsColor }
    }

    /// Copia una imagen elegida a la carpeta de Hive para que no dependa de dónde estaba.
    public func importIcon(from url: URL) -> String? {
        let dir = environment.paths.iconsDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
        let destination = dir.appendingPathComponent("\(UUID().uuidString).\(ext)")
        do {
            try FileManager.default.copyItem(at: url, to: destination)
            return destination.path
        } catch {
            alert = AppAlert(title: String(localized: "No pude usar la imagen"), message: error.localizedDescription)
            return nil
        }
    }

    /// Mueve repos. Los índices son de la lista que se ve sin «Terminales» (ver `visibleProjects`);
    /// lo que se guarda como orden manual es el orden que se ve, con el cambio. Un proyecto no cambia
    /// de grupo por moverlo: las vistas usan `moveProjects(in:from:to:)`.
    public func moveProjects(from source: IndexSet, to destination: Int) {
        var visible = visibleProjects.map(\.project).filter { !$0.isScratch }
        visible.moveItems(fromOffsets: source, toOffset: destination)
        projects = visible + (projects.scratch.map { [$0] } ?? [])
        scheduleSave()
    }

    public func moveBranches(in projectId: UUID, from source: IndexSet, to destination: Int) {
        projects.updateProject(projectId) { $0.branches.moveItems(fromOffsets: source, toOffset: destination) }
        scheduleSave()
    }

    /// Los índices son de las sesiones visibles (sin las archivadas), como las muestra el sidebar.
    public func moveSessions(in branchId: UUID, from source: IndexSet, to destination: Int) {
        projects.moveSessions(in: branchId, fromOffsets: source, toOffset: destination)
        scheduleSave()
    }

    /// Mueve una pestaña a cualquier lugar, también entre las de otra rama. `index` es su lugar nuevo,
    /// contado sin ella.
    public func moveTab(_ id: UUID, to index: Int) {
        guard let project = sessionContext(id)?.project else { return }
        let moved = ProjectTabs.moving(project, tab: id, to: index)
        guard moved != project else { return }
        projects.updateProject(project.id) { $0 = moved }
        scheduleSave()
    }

    /// Un lugar a la izquierda (-1) o a la derecha (+1).
    public func moveTab(_ id: UUID, by delta: Int) {
        guard let position = tabPosition(of: id), (0..<position.count).contains(position.index + delta) else { return }
        moveTab(id, to: position.index + delta)
    }

    /// El lugar de una pestaña entre todas las de su proyecto.
    public func tabPosition(of id: UUID) -> (index: Int, count: Int)? {
        guard let project = sessionContext(id)?.project else { return nil }
        let tabs = ProjectTabs.make(project).tabs
        return tabs.firstIndex { $0.id == id }.map { ($0, tabs.count) }
    }

    /// Si hay un orden a mano que deshacer: con una sola rama, las pestañas ya van por rama.
    public func canResetTabOrder(_ project: Project) -> Bool {
        ProjectTabs.hasManualOrder(project) && ProjectTabs.make(project).showBranch
    }

    /// «Volver al orden por rama».
    public func resetTabOrder(_ projectId: UUID) {
        guard let project = project(projectId), ProjectTabs.hasManualOrder(project) else { return }
        projects.updateProject(projectId) { $0 = ProjectTabs.byBranch(project) }
        scheduleSave()
        let orders = project.allSessions.map { ($0.id, $0.tabOrder) }
        offerUndo(String(localized: "Volviste al orden por rama")) { [weak self] in
            guard let self else { return }
            for (id, order) in orders { projects.updateSession(id) { $0.tabOrder = order } }
            scheduleSave()
        }
    }

    /// Posición entre sus hermanos visibles. Un proyecto, entre los de su grupo (fijados, activos o apagados).
    public func position(of item: SidebarItem) -> (index: Int, count: Int)? {
        if case .project(let id) = item {
            guard project(id)?.isScratch == false else { return nil }
            return projectOrdering.position(of: id, in: projects)
        }
        return projects.position(of: item)
    }

    /// Sube (-1) o baja (+1) un elemento un lugar (un proyecto, dentro de su grupo).
    public func move(_ item: SidebarItem, by delta: Int) {
        if case .project(let id) = item {
            guard project(id)?.isScratch == false, let moved = projectOrdering.moving(projects, id: id, by: delta) else { return }
            projects = moved
            scheduleSave()
            return
        }
        if projects.move(item, by: delta) { scheduleSave() }
    }
}

/// Corre un deshacer una sola vez, venga de la cápsula o de ⌘Z.
@MainActor
private final class UndoOnce {
    private var done = false

    func run(_ undo: () -> Void) {
        guard !done else { return }
        done = true
        undo()
    }
}
