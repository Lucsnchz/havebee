import HiveCore
import Foundation

extension AppStore {
    /// Se escribe al cambiar de estado, no recién al salir: también cubre una caída de la app.
    /// El guardado inmediato evita perder un Stop/permiso por el debounce de la persistencia normal.
    func recordPendingWork(_ rt: SessionRuntime, status: SessionStatus) {
        guard !isShuttingDown, !rt.isStopping, rt.kind.isAgent, rt.kind != .gemini,
              let ctx = sessionContext(rt.sessionId) else { return }
        let previous = ctx.session.pendingWork
        let pending: PendingAgentWork?
        let sameWork = previous.map {
            $0.launchId == rt.launchId && $0.backgroundAgents == rt.backgroundAgents
                && $0.backgroundCommands == rt.backgroundCommands
        } ?? false
        if status == .working {
            guard !rt.manuallyInterrupted else { return }
            if sameWork { return }
            pending = PendingAgentWork(launchId: rt.launchId, since: environment.now(),
                                       backgroundAgents: rt.backgroundAgents, backgroundCommands: rt.backgroundCommands)
        } else if status == .waiting, rt.backgroundCommands > 0, !rt.manuallyInterrupted {
            // Terminó el turno esperando comandos en segundo plano (tests, un build): cuando terminen,
            // el agente sigue solo. Si la sesión se corta antes, mueren con ella y nadie lo despierta.
            // Desde ahora: la respuesta final de este turno ya quedó escrita en el transcript.
            if sameWork { return }
            pending = PendingAgentWork(launchId: rt.launchId, since: environment.now(), backgroundCommands: rt.backgroundCommands)
        } else if status.needsYou {
            pending = nil
        } else {
            return
        }
        guard previous != pending else { return }
        projects.updateSession(rt.sessionId) { $0.pendingWork = pending }
        saveNow()
    }

    func clearPendingWork(_ id: UUID) {
        guard sessionContext(id)?.session.pendingWork != nil else { return }
        projects.updateSession(id) { $0.pendingWork = nil }
        saveNow()
    }

    /// Un Stop pudo llegar al disco cuando Hive ya no alcanzaba a procesarlo. Se aplica antes de
    /// purgar eventos y de abrir cualquier conversación, sin avisos ni nuevos procesos.
    func reconcileInterruptedWork() {
        // La que siguió con el guardián no se interrumpió: lo que falte lo cuentan sus hooks.
        let pending = projects.flatMap(\.allSessions).filter { $0.pendingWork != nil && runtimes[$0.id]?.isRunning != true }
        guard !pending.isEmpty else { return }
        let events = EventWatcher.pendingEvents(in: environment.paths.eventsDir)
        var changed = false
        for session in pending {
            let work = InterruptedWork.reconcile(session, events: events,
                                                isSubagentThread: environment.agents.isCodexSubagentThread)
            if work != session.pendingWork {
                projects.updateSession(session.id) { $0.pendingWork = work }
                changed = true
            }
        }
        if changed { saveNow() }
    }

    // MARK: - Retomar desde el Inicio

    /// En qué está una sesión que quedó a medias.
    enum InterruptedState: Equatable {
        case ready
        case resuming
        /// No se puede retomar todavía. El motivo sigue a «Quedó a mitad de una tarea, pero…».
        case blocked(String)

        var text: String {
            switch self {
            case .ready: String(localized: "Quedó a mitad de una tarea.")
            case .resuming: String(localized: "Retomando la tarea…")
            case .blocked(let reason): String(localized: "Quedó a mitad de una tarea, pero \(reason).")
            }
        }
    }

    func interruptedState(_ session: Session, branch: Branch, project: Project) -> InterruptedState {
        if let reason = resumeBlock(branch, project: project) { return .blocked(reason) }
        if runtimes[session.id]?.lostConversation == true { return .blocked(String(localized: "no encuentro su conversación: al abrirla empieza una nueva")) }
        return resuming.contains(session.id) || runtimes[session.id]?.isLaunching == true ? .resuming : .ready
    }

    /// Por qué no se puede poner a trabajar a nadie en esa rama: el agente seguiría su tarea en otra, o en
    /// una carpeta que no está.
    private func resumeBlock(_ branch: Branch, project: Project) -> String? {
        if removingBranches.contains(branch.id) { return String(localized: "la rama se está quitando") }
        if branch.setupCommand != nil { return String(localized: "la rama todavía se está preparando") }
        if isMissing(branch) { return String(localized: "no encuentro la carpeta de la rama") }
        if !isActive(branch, in: project) {
            let head = mainHead(of: project.id)
            return head.isEmpty ? String(localized: "la carpeta está en otra rama") : String(localized: "la carpeta está en «\(head)»")
        }
        return gitProblems[project.id] != nil && !headConfirmed(branch, in: project) ? String(localized: "git no responde en este proyecto") : nil
    }

    /// Las que se pueden retomar ahora: ni las que ya volvieron a arrancar, ni las que tienen algo que lo impide.
    func resumable(_ ids: [UUID]) -> [UUID] {
        ids.filter { id in
            guard let ctx = sessionContext(id), ctx.session.wasInterrupted(status: runtimes[id]?.status) else { return false }
            return interruptedState(ctx.session, branch: ctx.branch, project: ctx.project) == .ready
        }
    }

    /// «Retomar las 3»: las abre de fondo, sin sacarte del Inicio. Las que no se pueden, quedan como están; de
    /// las que resultan no tener cómo seguir, lo dice al final.
    func resumeInterrupted(_ ids: [UUID]) {
        let ready = resumable(ids)
        guard !ready.isEmpty else { return }
        resuming += ready
        showNotice(ready.count == 1 ? String(localized: "Retomando la tarea interrumpida") : String(localized: "Retomando \(ready.count) tareas"))
        continueResuming()
    }

    /// De a una: dos de Codex que arrancan a la vez sin saber cuál era su conversación podrían quedarse
    /// con la misma. Las que esperan que git confirme su rama siguen cuando la confirma (ver `applyHeads`).
    func continueResuming() {
        guard resumeTask == nil, !resuming.isEmpty else { return }
        resumeTask = Task { [weak self] in
            var report = ResumeReport()
            while await self?.resumeNext(&report) == true {}
            self?.resumeTask = nil
            if let text = report.text { self?.showNotice(text) }
        }
    }

    /// Falso si no queda ninguna para abrir ahora.
    private func resumeNext(_ report: inout ResumeReport) async -> Bool {
        let next = resuming.first { id in
            guard let ctx = sessionContext(id) else { return true }
            return headConfirmed(ctx.branch, in: ctx.project) || resumeBlock(ctx.branch, project: ctx.project) != nil
        }
        guard let id = next else { return false }
        // Mientras esperaba su turno la pudiste abrir, archivar o cambiar de rama.
        if let ctx = sessionContext(id), ctx.session.wasInterrupted(status: runtimes[id]?.status),
           resumeBlock(ctx.branch, project: ctx.project) == nil {
            if let binary = ctx.session.kind.binary, environment.processes.resolve(binary, path: currentPATH) == nil {
                alert = AgentAvailability.installAlert(for: ctx.session.kind)
            } else {
                var result: LaunchResult?
                await launch(id, onlyToResume: true) { result = $0 }?.value
                switch result {
                case .started: report.resumed += 1
                case .missingFolder: _ = folderExists(ctx.project.directory(for: ctx.branch), project: ctx.project, branch: ctx.branch, warnKey: id)
                case .missingConversation:
                    runtimes[id]?.lostConversation = true
                    report.withoutConversation.append(ctx.session.name)
                case .nothingPending:
                    clearPendingWork(id)
                    report.alreadyDone.append(ctx.session.name)
                case .missingAgent, nil: break
                }
            }
        }
        resuming.removeAll { $0 == id }
        return true
    }
}
