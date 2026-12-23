import AppKit
import HiveCore

/// Sesiones: crear, lanzar, reiniciar, archivar.
extension AppStore {
    // MARK: - Sesiones

    /// Nueva sesión en una rama; si la rama está inactiva, primero pide el checkout.
    /// `start`: el pedido y las opciones con las que arranca (sin él, como siempre).
    public func requestNewSession(branchId: UUID, kind: SessionKind, start: SessionStart? = nil) {
        guard let ctx = branchContext(branchId), !removingBranches.contains(branchId), !isPreparing(ctx.branch) else { return }
        if !isActive(ctx.branch, in: ctx.project) {
            if let start {
                heldSessions.removeAll { $0.branchId == branchId && $0.start.secondOpinionOf == start.secondOpinionOf }
                heldSessions.append(NewSessionTarget(branchId: branchId, kind: kind, start: start))
            }
            requestCheckout(branchId: branchId, then: .createSession(kind, start))
            return
        }
        createSession(branchId: branchId, kind: kind, start: start)
    }

    /// Abre la hoja para crear una sesión con un pedido y opciones.
    public func openNewSession(branchId: UUID, kind: SessionKind) {
        guard let ctx = branchContext(branchId), !removingBranches.contains(branchId), !isPreparing(ctx.branch) else { return }
        let held = heldSessions.first { $0.branchId == branchId && $0.start.secondOpinionOf == nil }
        newSessionTarget = held ?? NewSessionTarget(branchId: branchId, kind: kind.takesPrompt ? kind : .claude)
    }

    /// Crea la sesión de la hoja. Si la hoja volvió con un pedido guardado, vale lo que dice ahora.
    func createSession(from target: NewSessionTarget, kind: SessionKind, start: SessionStart?) {
        heldSessions.removeAll { $0.id == target.id }
        requestNewSession(branchId: target.branchId, kind: kind, start: start)
    }

    /// Cancelaste la hoja. Un pedido guardado sigue ahí, salvo que le hayas borrado el texto: ya no lo querés.
    func cancelSession(from target: NewSessionTarget, start: SessionStart) {
        if start.cleaned?.prompt == nil { heldSessions.removeAll { $0.id == target.id } }
    }

    /// Abre la hoja, con el pedido ya escrito, para que `kind` opine sobre la sesión `id` en otra aparte y en
    /// solo lectura. La original no se corta ni cambia.
    public func openSecondOpinion(on id: UUID, from kind: SessionKind) {
        guard let ctx = sessionContext(id), ctx.session.secondOpinionAgents.contains(kind) else { return }
        // Si el agente se pasó a otra rama del proyecto, lo que hizo está ahí.
        let branch = agentDrift(id).flatMap { drift in ctx.project.branches.first { $0.name == drift.branchName } } ?? ctx.branch
        guard !removingBranches.contains(branch.id), !isPreparing(branch) else { return }
        let held = heldSessions.first { $0.branchId == branch.id && $0.kind == kind && $0.start.secondOpinionOf == id }
        newSessionTarget = held ?? NewSessionTarget(branchId: branch.id, kind: kind, start: SessionStart(
            prompt: AgentHandoff.secondOpinionPrompt, permissions: .readOnly, secondOpinionOf: id))
    }

    /// Todavía no se puede abrir una sesión en una rama que se está preparando: lo avisa.
    private func isPreparing(_ branch: Branch) -> Bool {
        guard branch.setupCommand != nil else { return false }
        if let runId = preparationRuns[branch.id] { showRun(runId) }
        showNotice(String(localized: "La sesión estará disponible cuando termine la preparación"))
        return true
    }

    func createSession(branchId: UUID, kind: SessionKind, start: SessionStart? = nil) {
        guard let ctx = branchContext(branchId), let session = addSession(to: branchId, kind: kind, start: start) else { return }
        heldSessions.removeAll { $0.branchId == branchId && $0.start == start }
        expanded.formUnion([ctx.project.id, branchId])
        select(.session(session.id))
        requestTerminalFocus(session.id)
    }

    /// Cómo terminó un lanzamiento.
    enum LaunchResult {
        case started, missingAgent, missingFolder
        /// Era solo para retomar su tarea y no se puede: no está la conversación, o ya no queda nada pendiente.
        case missingConversation, nothingPending
    }

    /// Crea y lanza la primera sesión de una rama recién preparada sin sacarte de donde estás: queda sin
    /// ver y avisa si arrancó o por qué no. (Las demás se lanzan al aparecer en pantalla.)
    func openInBackground(_ kind: SessionKind, start: SessionStart? = nil, in branch: Branch) {
        guard let session = addSession(to: branch.id, kind: kind, start: start) else { return }
        launch(session.id) { [weak self] result in
            // Mientras arrancaba la pudiste abrir: ya la estás viendo.
            guard let self, let rt = runtimes[session.id], !isOnScreen(session.id) else { return }
            // Salió con un pedido: que empezó se avisa cuando el agente lo recibe (ver `promptArrived`), y queda
            // sin ver cuando termina.
            if result == .started, rt.status == .working {
                rt.announcesStart = true
                return
            }
            rt.unseen = true
            updateBadge()
            @MainActor func tell(_ body: String, status: SessionStatus, label: String? = nil) {
                rt.news = SessionNews(text: body, date: self.environment.now(), failed: label != nil)
                self.postNotification(session.id, body: body, status: status, label: label)
            }
            switch result {
            case .started:
                tell(String(localized: "Terminó la preparación de la rama: ya podés usarla."), status: .idle)
            case .missingAgent:
                tell(String(localized: "La rama está lista, pero no encontré \(kind.label) en esta computadora. En la sesión está cómo instalarlo."),
                     status: rt.status, label: String(localized: "No se abrió"))
            case .missingFolder:
                tell(String(localized: "Terminó la preparación, pero no encuentro la carpeta de la rama: se borró o se movió por fuera de Havebee."),
                     status: rt.status, label: String(localized: "No se abrió"))
            case .missingConversation, .nothingPending: break // es nueva
            }
        }
    }

    func addSession(to branchId: UUID, kind: SessionKind, start: SessionStart?) -> Session? {
        guard let ctx = branchContext(branchId), ctx.branch.setupCommand == nil, !removingBranches.contains(branchId) else { return nil }
        let name = start?.secondOpinionOf == nil ? ctx.branch.nextSessionName(for: kind) : ctx.branch.nextSecondOpinionName
        let session = Session(name: name, kind: kind, createdAt: environment.now(),
                              tabOrder: projects.takeTabOrder(in: ctx.project.id), start: kind.takesPrompt ? start : nil)
        projects.updateBranch(branchId) { $0.sessions.append(session) }
        runtimes[session.id] = SessionRuntime(sessionId: session.id, kind: kind)
        scheduleSave()
        return session
    }

    /// Abre una sesión dormida de una rama inactiva: primero hace falta el checkout.
    public func openInactiveSession(_ id: UUID) {
        guard let ctx = sessionContext(id) else { return }
        requestCheckout(branchId: ctx.branch.id, then: .openSession(id))
    }

    /// Lanza el proceso de una sesión (agente o shell) en su terminal. Las búsquedas en disco
    /// (historial, MCP, conversaciones anteriores) corren fuera del hilo principal; la terminal se
    /// crea al volver, si la sesión sigue ahí y nadie la lanzó mientras tanto.
    /// `completion`: para lanzarla de fondo; ahí cómo terminó lo cuenta quien la pidió, sin alertas ni avisos.
    /// `onlyToResume`: si no puede seguir la tarea que quedó a medias, no la abre.
    @discardableResult
    func launch(_ id: UUID, onlyToResume: Bool = false, completion: ((LaunchResult) -> Void)? = nil) -> Task<Void, Never>? {
        guard !isShuttingDown, let ctx = sessionContext(id), !ctx.session.isArchived, let rt = runtimes[id], !rt.isRunning, !rt.isLaunching, !rt.isSwitchingAgent,
              !removingBranches.contains(ctx.branch.id), ctx.branch.setupCommand == nil,
              ctx.session.sentAway == nil, ctx.session.elsewhere == nil, !sendingAway.contains(id) else { return nil }
        guard !awaitingGuardian.contains(id) else {
            // Dos agentes con la misma conversación se pisan: se espera a saber si ya está corriendo, o a que se cierre.
            rt.isLaunching = true
            return Task { [weak self] in
                while self?.awaitingGuardian.contains(id) == true { try? await Task.sleep(for: .milliseconds(50)) }
                guard let self, rt.isLaunching, runtimes[id] === rt else { return }
                rt.isLaunching = false
                await launch(id, onlyToResume: onlyToResume, completion: completion)?.value
            }
        }
        let dir = ctx.project.directory(for: ctx.branch)
        guard folderExists(dir, project: ctx.project, branch: ctx.branch, warnKey: id, warns: completion == nil) else {
            completion?(.missingFolder)
            return nil
        }
        let builder = launchContextBuilder(for: ctx.session, project: ctx.project, branch: ctx.branch, directory: dir, resumeAsked: onlyToResume)
        guard environment.launchesInBackground else {
            startSession(id, with: builder.build(), directory: dir, onlyToResume: onlyToResume, completion: completion)
            return nil
        }
        rt.isLaunching = true
        // Codex y Gemini pueden no saber todavía cuál es su conversación y la buscan por carpeta: dos que se abren
        // juntas (una al lado de la otra) se quedarían con la misma. La segunda busca cuando la primera ya anotó la suya.
        let turn = [.codex, .gemini].contains(ctx.session.kind) ? "\(ctx.session.kind.rawValue) \(dir)" : nil
        let previous = turn.flatMap { conversationSearches[$0] }
        let task = Task { [weak self] in
            var builder = builder
            if let previous {
                await previous.value
                guard rt.isLaunching, let self else { return }
                builder.claimedAgentIds = self.projects.claimedAgentIds(ctx.session.kind, except: id)
            }
            let context = await Task.detached(priority: .userInitiated) { [builder] in builder.build() }.value
            // Se canceló mientras se armaba (se cortaron sus sesiones para borrar la carpeta).
            guard rt.isLaunching else { return }
            rt.isLaunching = false
            // Mientras tanto se pudo borrar, archivar o lanzar por otro lado.
            guard let self, self.runtimes[id] === rt, !rt.isRunning,
                  let current = self.sessionContext(id), !current.session.isArchived else { return }
            self.startSession(id, with: context, directory: dir, onlyToResume: onlyToResume, completion: completion)
        }
        if let turn { conversationSearches[turn] = task }
        return task
    }

    private func startSession(_ id: UUID, with context: LaunchContext, directory dir: String, onlyToResume: Bool,
                              completion: ((LaunchResult) -> Void)?) {
        let plan = LaunchPlanner.plan(context)
        guard !onlyToResume || plan.continuesInterruptedWork else {
            completion?(context.findsConversation ? .nothingPending : .missingConversation)
            return
        }
        if let result = startSession(id, plan: plan, directory: dir, announces: completion == nil) { completion?(result) }
    }

    /// Junta lo que hace falta para armar el contexto de lanzamiento (sin tocar el disco todavía).
    func launchContextBuilder(for session: Session, project: Project, branch: Branch, directory: String,
                              resumeAsked: Bool = false) -> LaunchContextBuilder {
        let settings = environment.settings()
        return LaunchContextBuilder(
            session: session, project: project, branch: branch, directory: directory, path: currentPATH,
            inheritedEnvironment: environment.inheritedEnvironment, paths: environment.paths, agents: environment.agents,
            claudeInline: settings.claudeInline, historyHint: settings.historyHint, claudeUsage: settings.showClaudeUsage,
            answersPermissions: settings.answersPermissions, claimedAgentIds: projects.claimedAgentIds(session.kind, except: session.id), now: environment.now(),
            resumeAsked: resumeAsked)
    }

    /// Crea la terminal y arranca el proceso según el plan. Nil si ya no había que lanzarla.
    private func startSession(_ id: UUID, plan: LaunchPlan, directory dir: String, announces: Bool) -> LaunchResult? {
        guard !isShuttingDown, let ctx = sessionContext(id), let rt = runtimes[id], ctx.branch.setupCommand == nil,
              !removingBranches.contains(ctx.branch.id) else { return nil }
        let isBusy = plan.continuesInterruptedWork || plan.sendsPrompt
        if isBusy {
            // También cubre ⌘R antes de la primera revisión de git y un checkout mientras se
            // armaba el plan: nunca mandar a trabajar al agente en otra rama por un HEAD guardado.
            // (Si git no contesta, lo que pediste vos arranca igual, como cualquier sesión.)
            guard headConfirmed(ctx.branch, in: ctx.project)
                    || (plan.sendsPrompt && stuckHeads.contains(ctx.project.id)) else {
                rt.status = .dormant
                awaitingHead.insert(id)
                return nil
            }
            guard isActive(ctx.branch, in: ctx.project) else { return nil }
        }
        withdrawPermissions(rt, .gone)
        rt.pendingPermission = nil
        rt.waitingPermissions = []
        rt.launchId = UUID()
        rt.isStopping = false
        rt.manuallyInterrupted = false
        rt.turnEndedAt = nil
        rt.wroteHere = false
        rt.turnSignal = nil
        rt.heldTurn = nil
        rt.answeredAt = nil
        rt.closeRequest = AgentCloseRequest()
        rt.startupFailure = nil
        rt.lostConversation = false
        rt.draft = PromptDraft()
        rt.runningCommand = nil
        rt.foreground = nil
        rt.longCommand = LongCommandRule()
        var plan = plan
        plan.environment["HIVE_LAUNCH_ID"] = rt.launchId.uuidString
        let terminal = makeTerminal(for: ctx, runtime: rt)
        rt.lastNote = nil
        keep(terminal, id: rt.launchId, note: note(of: rt))
        terminal.capturesStartupOutput = ctx.session.kind == .codex
        terminal.restoreHistory(plan.restoredHistory, agent: ctx.session.kind)

        var started = true
        if let binary = plan.binary {
            if let executable = environment.processes.resolve(binary, path: currentPATH) {
                environment.processes.start(terminal, executable: executable, args: plan.args, environment: plan.environmentList, directory: dir)
            } else {
                let kind = ctx.session.kind
                let lines = [String(localized: "No encontré `\(binary)` en tu PATH."), "", String(localized: "Para instalar \(kind.label):"),
                             "  \(kind.installHint)", "", String(localized: "Después tocá «Reintentar».")]
                terminal.feed(text: "\r\n" + lines.map { $0.isEmpty ? "\r\n" : "  \($0)\r\n" }.joined())
                started = false
            }
        } else {
            environment.processes.start(terminal, executable: environment.loginShell, args: plan.args, environment: plan.environmentList, directory: dir)
        }

        let now = environment.now()
        projects.updateSession(id) { session in
            // El plan puede haber recuperado otro ID o descartado uno temporal que Codex no guardó.
            session.agentSessionId = plan.agentSessionId
            if started {
                session.lastLaunchedAt = now
                if plan.continuesInterruptedWork {
                    session.pendingWork = PendingAgentWork(launchId: rt.launchId, since: now)
                } else if session.pendingWork?.onlyIfAsked != true { // si solo la miraste, la tarea sigue a medias
                    session.pendingWork = nil
                }
                if plan.sendsPrompt { session.start?.promptSent = true } else { session.recoverUnconfirmedPrompt() }
            }
        }
        // El pedido ya salió: se sabe de qué trata sin esperar a que el agente avise.
        if started, plan.sendsPrompt, let prompt = ctx.session.start?.prompt { autoName(ctx.session, prompt: prompt) }
        saveNow()
        rt.hooksSeen = false
        // Al relanzarse, el agente vuelve a arrancar en la carpeta de su rama.
        rt.workingDirectory = nil
        rt.workingSince = started && isBusy ? now : nil
        rt.backgroundAgents = 0
        rt.backgroundCommands = 0
        rt.activity = AgentActivity()
        rt.activityText = nil
        rt.status = started ? (isBusy ? .working : .idle) : .exited(nil)
        // Codex no avisa que recibió el pedido con el que se abre.
        if started, plan.sendsPrompt, rt.kind == .codex { requestBegan(rt) }
        if started && plan.continuesInterruptedWork {
            history.append(HistoryEntry(date: now, role: .marker, text: InterruptedWork.marker),
                           sessionId: id, agentName: ctx.session.kind.label)
            historyVersions[id, default: 0] += 1
            if announces { showNotice(String(localized: "Retomando la tarea interrumpida")) }
        }
        return started ? .started : .missingAgent
    }

    /// La terminal de una sesión, con todo lo que se escucha de ella.
    func makeTerminal(for ctx: (project: Project, branch: Branch, session: Session), runtime rt: SessionRuntime) -> HiveTerminalView {
        let id = ctx.session.id
        let terminal = HiveTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        TerminalTheme.apply(to: terminal)
        // El cursor toma el color del proyecto: así sabés en cuál estás de un vistazo.
        terminal.caretColor = ctx.project.tint.nsColor
        // En los agentes, /clear deja lo anterior en el scroll con una divisoria.
        terminal.preservesScrollbackOnClear = ctx.session.kind.isAgent
        let events = TerminalEvents(
            onTitle: { [weak rt] title in rt?.title = title },
            onSignal: { [weak self] terminal, signal in self?.handle(signal, from: terminal, session: id) },
            onExit: { [weak self] terminal, code in self?.processExited(id, terminal: terminal, code: code) })
        terminal.processDelegate = events
        terminal.setProcessOutputHandler { [weak rt] in rt?.lastOutput = Date() }
        terminal.onUserInput = { [weak self, weak rt] data in
            guard let self, let rt, self.runtimes[id] === rt else { return }
            self.userInput(id, data)
        }
        // Un agente en pantalla completa tiene su propia manera de copiar.
        if !ctx.session.kind.isAgent {
            terminal.onCapturedDrag = { [weak self, weak terminal] in terminal.map { self?.explainSelection(in: $0) } }
        }
        rt.terminal = terminal
        rt.events = events
        return terminal
    }

    var currentPATH: String {
        loginPATH ?? LoginShell.fallbackPATH(home: environment.home.path, inherited: environment.inheritedEnvironment["PATH"])
    }

    /// Reinicia una sesión. En un agente con el proceso vivo, primero lo cierra y espera a que termine
    /// (ver `closeProcess`): así no retoma la conversación mientras la anterior sigue escribiendo. Un shell
    /// interactivo ignora SIGTERM, así que ahí no se espera: se cierra al soltar su terminal.
    public func relaunch(_ id: UUID) {
        guard let rt = runtimes[id], !rt.isSwitchingAgent else { return }
        // La estás atendiendo: lo que tenía sin ver ya no te espera.
        if rt.unseen { markSeen(rt) }
        guard rt.kind.isAgent, rt.isRunning, rt.terminal?.isProcessRunning == true else {
            replaceTerminal(id)
            return
        }
        rt.isStopping = false
        closeProcess(rt, restarting: true)
    }

    private func replaceTerminal(_ id: UUID) {
        guard let rt = runtimes[id] else { return }
        tearDown(rt.terminal)
        rt.terminal = nil
        rt.events = nil
        rt.status = .dormant
        launch(id)
    }

    public func stop(_ id: UUID) {
        guard let rt = runtimes[id] else { return }
        clearPendingWork(id)
        if rt.unseen { markSeen(rt) }
        rt.isStopping = true
        // Un hook atrasado tampoco la vuelve a anotar como pendiente si enseguida la reiniciás.
        rt.manuallyInterrupted = true
        rt.isSwitchingAgent = false
        if rt.isLaunching {
            // Todavía no arrancó nada: queda cerrada, con «Reanudar» a mano.
            rt.isLaunching = false
            rt.status = .exited(nil)
        }
        closeProcess(rt, restarting: false)
    }

    /// Pide que el proceso termine y, si no lo hace en el plazo, lo corta. Un agente cierra con SIGTERM y
    /// guarda su conversación, por eso tiene más tiempo. Lo que sigue lo decide `processExited` según
    /// `restarting`: si ya se estaba cerrando solo cambia eso, así vale lo último que pediste.
    private func closeProcess(_ rt: SessionRuntime, restarting: Bool) {
        guard let terminal = rt.terminal, terminal.isProcessRunning else { return }
        let closing = rt.status.isStopping
        setStatus(rt, .stopping(restarting: restarting), quiet: true, recordWork: false)
        guard !closing else { return }
        let grace = rt.kind.isAgent ? environment.agentStopGrace : 1
        terminal.hangUp(grace: grace, letsItSave: rt.kind.isAgent)
        Task { [weak self, weak rt, weak terminal] in
            try? await Task.sleep(nanoseconds: UInt64((grace + 3) * 1_000_000_000))
            guard let self, !isShuttingDown, let rt, let terminal, rt.terminal === terminal, terminal.isProcessRunning else { return }
            alert = AppAlert(title: rt.status == .stopping(restarting: true) ? String(localized: "No pude reiniciar la sesión") : String(localized: "No pude detener la sesión"),
                             message: String(localized: "El proceso sigue abierto aunque lo corté. Puede estar esperando un disco o una red que no contesta: se va a cerrar cuando macOS lo suelte."))
        }
    }

    /// Corta el proceso de una terminal y la saca de la pantalla.
    func tearDown(_ terminal: HiveTerminalView?) {
        terminal?.terminate()
        terminal?.removeFromSuperview()
    }

    /// Corta el proceso de una terminal y espera a que termine, como mucho `timeout` segundos.
    func waitForExit(_ terminal: HiveTerminalView, timeout: TimeInterval = 2) async {
        guard terminal.isProcessRunning else { return }
        let key = ObjectIdentifier(terminal)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            exitWaiters[key, default: []].append(continuation)
            terminal.terminate()
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.resumeExitWaiters(key)
            }
        }
    }

    private func resumeExitWaiters(_ key: ObjectIdentifier) {
        for continuation in exitWaiters.removeValue(forKey: key) ?? [] { continuation.resume() }
    }

    func processExited(_ id: UUID, terminal: HiveTerminalView, code: Int32?) {
        resumeExitWaiters(ObjectIdentifier(terminal))
        guard heldExits == nil || isShuttingDown else {
            heldExits?.append { [weak self] in self?.processExited(id, terminal: terminal, code: code) }
            return
        }
        // Ignoramos avisos de una terminal vieja que ya reemplazamos (o estamos reemplazando) al reiniciar.
        guard let rt = runtimes[id], rt.terminal === terminal else { return }
        if rt.kind == .codex, let code, code != 0,
           let failure = terminal.codexStartupFailure() {
            rt.startupFailure = failure
            if let draft = failure.unsentDraft {
                projects.updateSession(id) { $0.keepDraft(draft) }
                // Antes de reemplazar la terminal, incluso si el fallo llegó al reiniciarla.
                saveNow()
            }
        }
        if !isShuttingDown, sessionContext(id)?.session.start?.promptSent == true {
            projects.updateSession(id) { $0.recoverUnconfirmedPrompt() }
            saveNow()
        }
        if rt.status == .stopping(restarting: true), !isShuttingDown {
            replaceTerminal(id)
            return
        }
        if !isShuttingDown && code == 0 { clearPendingWork(id) }
        let closedByYou = rt.isStopping || rt.isSwitchingAgent
        if rt.kind.isAgent, !isShuttingDown, !closedByYou,
           AgentExit.closedByItself(status: rt.status, code: code, requested: rt.closeRequest.explainsExit(at: environment.now()),
                                    unseen: rt.unseen) {
            closedByItself(rt, code: code)
            return
        }
        rt.status = .exited(code)
        // Lo que quedó sin ver sigue ahí, salvo que la hayas cortado vos.
        if closedByYou { markSeen(rt) }
    }

    /// El agente se cerró solo: en rojo, sin ver si no la estabas mirando, y con aviso. Su tarea sigue
    /// anotada: al reabrirla la retoma.
    private func closedByItself(_ rt: SessionRuntime, code: Int32?) {
        let text = AgentExit.text(agent: rt.kind, status: rt.status, code: code)
        // Si ya te avisé que se cortó y todavía no la viste, es la misma mala noticia.
        let told = rt.status == .failed && rt.unseen
        setStatus(rt, .crashed(code), notify: told ? nil : text, recordWork: false)
        rt.statusNotice = text
    }

    func discardRecoveredDraft(_ id: UUID) {
        projects.updateSession(id) { $0.recoveredDraft = nil }
        saveNow()
    }

    // MARK: - Continuar con otra IA

    public func requestSwitchAgent(_ id: UUID, to kind: SessionKind) {
        guard let ctx = sessionContext(id), ctx.session.kind.reportsConversation, kind.reportsConversation,
              ctx.session.kind != kind, !ctx.session.isArchived, let rt = runtimes[id],
              !rt.isLaunching, !rt.isSwitchingAgent, !rt.status.isStopping,
              isActive(ctx.branch, in: ctx.project), !removingBranches.contains(ctx.branch.id) else { return }
        guard let binary = kind.binary, environment.processes.resolve(binary, path: currentPATH) != nil else {
            alert = AgentAvailability.installAlert(for: kind)
            return
        }
        confirmInterruption(.switchAgent, of: id) { [weak self] in self?.switchAgent(id, to: kind) }
    }

    private func switchAgent(_ id: UUID, to kind: SessionKind) {
        guard let ctx = sessionContext(id), !ctx.session.isArchived, ctx.session.kind != kind,
              let rt = runtimes[id], !rt.isSwitchingAgent, !rt.isLaunching, !rt.status.isStopping,
              isActive(ctx.branch, in: ctx.project), !removingBranches.contains(ctx.branch.id) else { return }
        let directory = ctx.project.directory(for: ctx.branch)
        guard folderExists(directory, project: ctx.project, branch: ctx.branch, warnKey: id) else { return }
        rt.isSwitchingAgent = true
        Task { [weak self] in
            guard let self else { return }
            defer { rt.isSwitchingAgent = false }
            if let terminal = rt.terminal {
                await waitForExit(terminal)
                // La detuviste mientras tanto.
                guard rt.isSwitchingAgent else { return }
                if terminal.isProcessRunning {
                    terminal.hangUp()
                    await waitForExit(terminal)
                }
                guard !terminal.isProcessRunning else {
                    alert = AppAlert(title: String(localized: "No pude cambiar de IA"), message: String(localized: "El proceso anterior sigue abierto. Detenelo y volvé a intentar."))
                    return
                }
            }
            guard canFinishAgentSwitch(id, runtime: rt) else { return }
            let history = self.history
            let agents = environment.agents
            let now = environment.now()
            let claimed = projects.claimedAgentIds(ctx.session.kind, except: id)
            let place = ctx.project.isScratch ? ctx.project.name : "\(ctx.project.name) › \(ctx.branch.name)"
            do {
                try await Task.detached(priority: .userInitiated) {
                    try history.prepareHandoff(session: ctx.session, place: place, agents: agents,
                                               directory: directory, excluding: claimed, now: now)
                }.value
            } catch {
                if canFinishAgentSwitch(id, runtime: rt) {
                    alert = AppAlert(title: String(localized: "No pude guardar el contexto para cambiar de IA"), message: error.localizedDescription)
                }
                return
            }
            guard canFinishAgentSwitch(id, runtime: rt) else { return }
            history.append(HistoryEntry(date: now, role: .marker,
                                        text: AgentHandoff.markerPrefix + "\(ctx.session.kind.label) → \(kind.label)"),
                           sessionId: id, agentName: kind.label)
            historyVersions[id, default: 0] += 1
            tearDown(rt.terminal)
            rt.terminal = nil
            environment.notifier.clear(id)
            try? FileManager.default.removeItem(at: environment.paths.usageDir.appendingPathComponent("\(id.uuidString).json"))
            projects.updateSession(id) {
                $0.kind = kind
                // Los IDs nativos no son intercambiables entre proveedores. El historial de Hive sí.
                $0.agentSessionId = nil
                $0.lastLaunchedAt = nil
                $0.handoffFrom = ctx.session.kind
                $0.autoNamed = false
                $0.lastActivityAt = now
                $0.pendingWork = nil
                $0.recoverUnconfirmedPrompt()
                $0.start = $0.start?.moving(to: kind)
            }
            runtimes[id] = SessionRuntime(sessionId: id, kind: kind)
            updateBadge()
            scheduleSave()
            launch(id)
            if selection == .session(id) { requestTerminalFocus(id) }
        }
    }

    private func canFinishAgentSwitch(_ id: UUID, runtime: SessionRuntime) -> Bool {
        guard runtime.isSwitchingAgent, runtimes[id] === runtime, let ctx = sessionContext(id) else { return false }
        return !ctx.session.isArchived && !removingBranches.contains(ctx.branch.id) && isActive(ctx.branch, in: ctx.project)
    }

    // MARK: - Confirmar antes de cortar

    /// Reiniciar desde un menú o con ⌘R: si cortaría algo en curso (ver `InterruptRule`), primero pregunta.
    public func requestRestart(_ id: UUID) {
        guard runtimes[id] != nil else { return }
        confirmInterruption(.restart, of: id) { [weak self] in self?.relaunch(id) }
    }

    /// Detener desde un menú o con ⌘.: si cortaría algo en curso, primero pregunta.
    public func requestStop(_ id: UUID) {
        guard runtimes[id] != nil else { return }
        confirmInterruption(.stop, of: id) { [weak self] in self?.stop(id) }
    }

    /// Lo que hay que confirmar antes de `action`, o nil si no corta nada en curso: un agente que
    /// trabaja, espera permiso o está en pausa, o una Terminal con un proceso en primer plano.
    func interruptConfirmation(_ action: SessionInterruption, of id: UUID) -> InterruptConfirmation? {
        guard let rt = runtimes[id], rt.isRunning, let ctx = sessionContext(id) else { return nil }
        return InterruptRule.confirmation(for: action, sessionName: ctx.session.name, isAgent: rt.kind.isAgent,
                                          status: rt.status, foregroundJob: rt.runningJob)
    }

    private func confirmInterruption(_ action: SessionInterruption, of id: UUID, perform: @escaping () -> Void) {
        guard let confirmation = interruptConfirmation(action, of: id) else {
            perform()
            return
        }
        alert = AppAlert(title: confirmation.title, message: confirmation.message, actionTitle: confirmation.actionTitle,
                         isDestructive: true, action: perform)
    }

    /// Sesiones de agente esperando tu permiso (a mitad de una herramienta): al salir también se cortan.
    var permissionCount: Int { runtimes.values.filter(isAskingPermission).count }
    private func isAskingPermission(_ rt: SessionRuntime) -> Bool { rt.kind.isAgent && rt.isRunning && rt.status == .attention }

    /// Sesiones en pausa por el límite de uso: al salir, Claude pierde la espera.
    var pausedCount: Int { runtimes.values.filter(isPaused).count }
    private func isPaused(_ rt: SessionRuntime) -> Bool { rt.isRunning && rt.status == .paused }

    /// Sesiones de Terminal con un proceso en primer plano (un `npm run dev`, un build).
    var busyTerminalsCount: Int { runtimes.values.filter(hasForegroundJob).count }
    private func hasForegroundJob(_ rt: SessionRuntime) -> Bool { !rt.kind.isAgent && rt.isRunning && rt.terminal?.foregroundJob != nil }

    /// Lo que está trabajando o se perdería al salir, sin lo que sigue solo; nil si no hay nada que preguntar.
    func quitMessage(leaving: Leaving) -> String? {
        let cut = runtimes.values.filter { !stays($0, leaving: leaving) }
        return QuitWarning.message(working: cut.filter { $0.status == .working }.count,
                                   commands: commandRuns.filter { $0.running && !stays($0, leaving: leaving) }.count,
                                   permission: cut.filter(isAskingPermission).count, paused: cut.filter(isPaused).count,
                                   processes: cut.filter(hasForegroundJob).count,
                                   texts: unsentTexts(leaving: leaving).count, comments: unsentDiffComments)
    }

    /// Qué se corta y qué vuelve si Havebee se reinicia ahora. `leaving`: lo que sigue sin ella; si no se dice, lo de
    /// un reinicio.
    func restartSummary(leaving: Leaving? = nil) -> RestartSummary {
        let leaving = leaving ?? leavingOnRestart
        var summary = RestartSummary(unsent: unsentTexts(leaving: leaving))
        for session in projects.flatMap(\.allSessions) where !session.isArchived {
            guard let rt = runtimes[session.id], rt.isRunning else { continue }
            if stays(rt, leaving: leaving) {
                if isBusy(rt) { summary.continuing.append(rt.runningJob.flatMap { $0.isEmpty ? nil : $0 } ?? session.name) }
            } else if !rt.kind.isAgent {
                if let job = rt.runningJob { summary.lost.append(job.isEmpty ? session.name : job) }
            } else if rt.status == .attention || (rt.status == .waiting && rt.statusNotice == Self.startStalledNotice) {
                // Pide permiso, o pregunta algo antes de empezar con tu pedido, que volvería como borrador.
                summary.cut.append(session.name)
            } else if rt.status == .working || rt.status == .paused || rt.backgroundCommands > 0 {
                // Lo mismo que decide `recordPendingWork`: Gemini y lo que interrumpiste no se retoman, y un
                // pedido que el agente todavía no confirmó vuelve como borrador. En pausa por el límite, el
                // pedido quedó pendiente y reiniciar perdería la espera de Claude.
                if rt.kind == .gemini || rt.manuallyInterrupted || session.start?.promptSent == true {
                    summary.cut.append(session.name)
                } else {
                    summary.resuming.append(session.name)
                }
            }
        }
        summary.unsent += diffReviews.keys.sorted().filter { unsentDiffComments(in: $0) > 0 }.map { String(localized: "el diff de \(($0 as NSString).lastPathComponent)") }
        for run in commandRuns where run.running {
            if stays(run, leaving: leaving) { summary.continuing.append(run.name) } else { summary.lost.append(run.name) }
        }
        summary.operations = runningOperations()
        return summary
    }

    /// Dónde dejaste algo escrito sin mandar, sin los comentarios de los diffs (ver `unsentDiffComments`).
    var unsentTexts: [String] { unsentTexts(leaving: .nothing) }

    /// Lo escrito en una terminal que sigue queda ahí.
    private func unsentTexts(leaving: Leaving) -> [String] {
        // Una archivada ya no está en el Inicio: lo que le dejaste escrito ahí no lo podrías ver ni borrar.
        // Vuelve con ella si la restaurás.
        let sessions = projects.flatMap(\.allSessions).filter { session in
            guard !session.isArchived else { return false }
            if homeReplies.hasDraft(session.id) { return true }
            guard let rt = runtimes[session.id] else { return false }
            return rt.isRunning && rt.kind.isAgent && rt.draft.hasText && !stays(rt, leaving: leaving)
        }
        return sessions.map(\.name) + (homeReplies.hasManyText ? [String(localized: "Responder a varias")] : []) + unsentPrompts
    }

    /// Los pedidos que esperan un checkout que no se hizo. No cuentan el de una segunda opinión sin cambiar, que ya
    /// viene escrito, ni uno al que no se puede volver: se quitó la rama, o la charla sobre la que se pedía opinar.
    private var unsentPrompts: [String] {
        heldSessions.compactMap { held in
            guard held.start.prompt != nil, let branch = branchContext(held.branchId)?.branch else { return nil }
            if let other = held.start.secondOpinionOf {
                guard held.start.prompt != AgentHandoff.secondOpinionPrompt, sessionContext(other)?.session.isArchived == false else { return nil }
            }
            return String(localized: "el pedido para la rama \(branch.name)")
        }
    }

    /// Lo que está haciendo Havebee por su cuenta: git (un push, un checkout, un worktree que se crea o se
    /// borra), un clon de la cuenta o una sesión que va o viene de otra computadora.
    private func runningOperations() -> [String] {
        var operations: [String] = []
        let git = gitOperations + remoteOperations.count + removingBranches.count
        if git > 0 { operations.append(git == 1 ? String(localized: "una operación de git") : String(localized: "\(git) operaciones de git")) }
        for id in cloningAway {
            operations.append(awayProjects.first { $0.id == id }.map { String(localized: "el clon de «\($0.name)»") } ?? String(localized: "un clon"))
        }
        if !sendingAway.isEmpty {
            operations.append(String(localized: "un envío a otra computadora"))
        } else if handoffProgress?.isBusy == true {
            operations.append(String(localized: "las sesiones que estás trayendo"))
        }
        return operations
    }

    /// Si reiniciar ahora cortaría algo o perdería lo que estás haciendo.
    var isBusyForRestart: Bool {
        let summary = restartSummary()
        return !summary.isEmpty || !summary.unsent.isEmpty || hasOpenSheet || night.isOn || night.isWorking || races.contains(where: \.isRunning)
            || reviews.values.contains(where: \.isActive)
    }

    /// Una hoja puede tener algo a medio escribir. Además, macOS no cierra una app que tiene una abierta.
    private var hasOpenSheet: Bool {
        newBranchTarget != nil || newSessionTarget != nil || customizeTarget != nil || commandEditor != nil || mcpEditor != nil || diffTarget != nil
            || handoffSheet != nil || rename != nil || pendingCheckout != nil || pendingRemoval != nil || alert != nil || showSwitcher
            || homeReplies.showsMany || showsNight || raceTarget != nil
    }

    // MARK: - Archivar

    /// Archivar desde un menú, la X de la pestaña o con ⌘W: si cortaría algo en curso, primero pregunta.
    public func requestArchive(_ id: UUID) {
        guard runtimes[id] != nil else { return }
        confirmInterruption(.archive, of: id) { [weak self] in self?.archive(id) }
    }

    public func archive(_ id: UUID) {
        // Una ya archivada no se vuelve a archivar (le cambiaría la fecha y el deshacer la restauraría).
        guard let ctx = sessionContext(id), !ctx.session.isArchived else { return }
        stopArchived(id)
        // Con otra al lado, queda ella a todo el ancho.
        let neighbor = openPair?.other(than: id) ?? ctx.project.neighborSession(of: id)
        let pair = pairs[ctx.project.id].flatMap { $0.contains(id) ? $0 : nil }
        let now = environment.now()
        projects.updateSession(id) { $0.archivedAt = now }
        scheduleSave()
        let wasOpen = selection == .session(id)
        if wasOpen {
            select(neighbor.map { .session($0) } ?? .branch(ctx.branch.id))
        }
        offerUndo(String(localized: "Archivaste «\(ctx.session.name)»")) { [weak self] in self?.restoreArchived(id, select: wasOpen, beside: pair) }
    }

    /// Una archivada deja de correr y ya no te espera.
    func stopArchived(_ id: UUID) {
        clearPendingWork(id)
        if let rt = runtimes[id] {
            rt.isStopping = true
            rt.isLaunching = false
            rt.isSwitchingAgent = false
            tearDown(rt.terminal)
            rt.terminal = nil
            rt.status = .dormant
            rt.unseen = false
        }
        environment.notifier.clear(id)
        updateBadge()
    }

    public func unarchive(_ id: UUID) {
        restoreArchived(id, select: true)
    }

    /// Saca una sesión del archivo; `select`: abrirla (si era la que estabas mirando). `beside`: el par en el que
    /// estaba, que vuelve si la otra sigue abierta sola.
    func restoreArchived(_ id: UUID, select reopen: Bool, beside pair: SessionPair? = nil) {
        guard sessionContext(id)?.session.isArchived == true else { return }
        projects.updateSession(id) { $0.archivedAt = nil }
        if let ctx = sessionContext(id) {
            expanded.formUnion([ctx.project.id, ctx.branch.id])
            if let pair, let other = pair.other(than: id), selection == .session(other), pairs[ctx.project.id] == nil {
                pairs[ctx.project.id] = pair
            }
        }
        scheduleSave()
        if reopen { select(.session(id)) }
    }
}
