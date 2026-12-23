import AppKit
import HiveCore

/// Estado de los agentes: lo que escribís, sus eventos, el silencio y los avisos.
extension AppStore {
    // MARK: - Estado de los agentes

    func userInput(_ id: UUID, _ data: ArraySlice<UInt8>) {
        guard !isShuttingDown, let rt = runtimes[id], !rt.isSwitchingAgent, !rt.status.isStopping, !rt.isStopping else { return }
        if rt.unseen { markSeen(rt) }
        withdrawPermissions(rt, .seen)
        guard rt.kind.isAgent else {
            rt.lastKey = environment.now()
            if ["c", "d", "\\"].contains(where: { TerminalInput.isControl($0, data) }) { rt.lastInterrupt = rt.lastKey }
            return
        }
        rt.closeRequest.typed(data, at: environment.now())
        // Con un permiso pendiente las teclas lo contestan: no son parte de un pedido.
        // En Codex, Tab manda lo escrito o lo deja en cola; de uno viejo, que no manda la señal, no se sabe.
        if rt.status != .attention { rt.draft.type(data, tabSends: rt.turnSignal != nil) }
        if TerminalInput.isSubmit(data) { rt.wroteHere = true }
        // Un pedido se contesta con Enter, con Esc o con una letra; las flechas solo eligen.
        if data.first != 0x1B || TerminalInput.isLoneEscape(data) || TerminalInput.isSubmit(data) {
            if rt.turnSignal == .blocked { rt.answeredAt = environment.now() }
            rt.waitingPermissions = []
        }
        // Con un turno de Codex en curso, la tecla no dice qué pasó: Ctrl+C pudo borrar solo el texto y Esc,
        // rechazar un pedido y seguir. Lo cuenta su señal, que llega enseguida si el turno se frenó.
        if rt.turnSignal == .working || rt.turnSignal == .blocked,
           TerminalInput.isControl("c", data) || TerminalInput.isLoneEscape(data) { return }
        if TerminalInput.isControl("c", data) {
            // Ctrl+C también es una interrupción manual; no se continúa sola al volver a abrir.
            rt.backgroundAgents = 0
            rt.backgroundCommands = 0
            rt.manuallyInterrupted = true
            rt.statusNotice = nil
            setStatus(rt, .waiting, quiet: true)
            return
        }
        if TerminalInput.isLoneEscape(data) {
            // Esc rechaza el pedido de permiso, interrumpe al agente o cancela la espera del límite: ya no
            // trabaja ni espera nada, te toca a vos. No hace falta avisarte: lo acabás de hacer vos.
            if rt.backgroundAgents > 0 {
                // Esc no frena a los subagentes ni al workflow en segundo plano: si rechazaste un permiso
                // de uno de ellos, los demás siguen trabajando.
                if rt.status == .attention { setStatus(rt, .working) }
            } else if [.attention, .working, .paused].contains(rt.status) || (rt.status == .waiting && rt.notice != nil) {
                rt.workingSince = nil
                rt.manuallyInterrupted = true
                rt.statusNotice = nil
                setStatus(rt, .waiting, quiet: true)
            }
            return
        }
        // Enter en un agente: mandaste un prompt o aprobaste algo, así que empieza a trabajar. No cuentan
        // el salto de línea (Shift+Enter, ⌥Enter) ni lo que llega dentro de un pegado.
        guard TerminalInput.isSubmit(data) else { return }
        rt.manuallyInterrupted = false
        guard rt.status != .working else { return }
        // Le escribiste: cuenta como usada hoy para el orden de los proyectos, también en un agente
        // que no avisa con hooks (Gemini), donde ningún evento lo anota.
        let now = environment.now()
        projects.updateSession(id) { $0.lastActivityAt = now }
        scheduleSave()
        // En pausa, Enter puede ser del menú que abre Claude al llegar al límite. Si le escribiste algo,
        // lo confirma su hook.
        guard rt.status != .paused else {
            rt.pause?.answerMenu()
            return
        }
        // Aprobaste un pedido de Codex, pero puede haber otro esperando en el mismo lugar: ahí sigue frenado y
        // no repite la señal. Si de verdad siguió, lo dice.
        guard rt.turnSignal != .blocked else { return }
        // En Claude/Grok los hooks confirman el envío real: Enter en un menú o /status no es trabajo.
        // Codex no tiene hook de inicio; al recuperar se exige evidencia nueva en su rollout.
        setStatus(rt, .working, recordWork: rt.kind == .codex)
    }

    /// Lo que contaron los agentes que siguieron mientras Havebee no estaba. Avisa una vez por sesión, y solo si lo
    /// último todavía te espera: un permiso que ya se resolvió no es novedad.
    func catchUp(on events: [HiveEvent]) {
        heldNotifications = [:]
        handle(events)
        let held = heldNotifications ?? [:]
        heldNotifications = nil
        for (id, notification) in held where runtimes[id]?.unseen == true && runtimes[id]?.status == notification.status {
            postNotification(id, body: notification.body, status: notification.status, label: notification.label)
        }
    }

    /// Aplica los eventos de los agentes (los decide `AgentEventInterpreter`).
    func handle(_ events: [HiveEvent]) {
        guard !isShuttingDown else { return }
        for event in events {
            guard let rt = runtimes[event.sessionId], rt.isRunning, let ctx = sessionContext(event.sessionId) else { continue }
            guard !rt.isSwitchingAgent, !rt.isStopping, event.source == ctx.session.kind.rawValue,
                  event.launchId.map({ $0 == rt.launchId }) ?? (ctx.session.handoffFrom == nil) else { continue }
            // Los títulos y resúmenes automáticos no son actividad del agente principal.
            guard !CodexInternalTurn.isCompletion(event) else { continue }
            // Un aviso auxiliar desconocido tampoco puede reemplazar una conversación persistida.
            if event.source == "codex", let incoming = event.payload["thread-id"]?.string,
               let current = ctx.session.agentSessionId, incoming != current,
               environment.agents.codexRolloutURL(current) != nil,
               !environment.agents.isCodexConversation(incoming, in: ctx.project.directory(for: ctx.branch)) {
                continue
            }
            rt.hooksSeen = true
            // Codex ya arrancó: lo que imprime no hace falta para explicar un fallo de arranque.
            rt.terminal?.capturesStartupOutput = false
            rt.lastEventAt = environment.now()
            // Un thread de Codex distinto del de la sesión puede ser de un subagente: esos avisos se ignoran.
            var outcome = AgentEventInterpreter.interpret(event, status: rt.status, agentSessionId: ctx.session.agentSessionId,
                                                          isSubagentThread: environment.agents.isCodexSubagentThread,
                                                          pendingPermission: rt.pendingPermission,
                                                          inBackground: rt.backgroundAgents > 0)
            trackWaiting(event, outcome: &outcome, in: rt)
            if !outcome.history.isEmpty {
                let place = ctx.project.isScratch ? ctx.project.name : "\(ctx.project.name) › \(ctx.branch.name)"
                history.ensureMarkdown(session: ctx.session, place: place)
                for entry in outcome.history {
                    let role = entry.role == .user && HavebeeText.isOurs(entry.text) ? HistoryEntry.Role.system : entry.role
                    history.append(HistoryEntry(date: heldNotifications == nil ? environment.now() : event.date ?? environment.now(), role: role, text: entry.text, agent: ctx.session.kind),
                                   sessionId: ctx.session.id, agentName: ctx.session.kind.label)
                }
                historyVersions[ctx.session.id, default: 0] += 1
                if let prompt = outcome.history.first(where: { $0.role == .user && !HavebeeText.isOurs($0.text) })?.text {
                    autoName(ctx.session, prompt: prompt)
                    // Codex lo cuenta recién al terminar: ahí vale cuando se pone a trabajar (ver `setStatus`).
                    if rt.kind != .codex, !prompt.hasPrefix("<") { requestBegan(rt) }
                }
            }
            if outcome.reply != nil || outcome.history.contains(where: { $0.role == .user }) { promptArrived(rt, outcome) }
            if event.source == "claude" { keepPermissions(event) }
            keepTranscript(event, outcome: outcome, session: ctx.session)
            if outcome.agentSessionId != nil || outcome.reply != nil || outcome.touchesActivity {
                let now = environment.now()
                projects.updateSession(event.sessionId) { session in
                    if let id = outcome.agentSessionId { session.agentSessionId = id }
                    if let reply = outcome.reply { session.lastMessage = reply }
                    if outcome.touchesActivity { session.lastActivityAt = now }
                }
                scheduleSave()
            }
            if let agents = outcome.backgroundAgents, agents != rt.backgroundAgents { rt.backgroundAgents = agents }
            if let commands = outcome.backgroundCommands { rt.backgroundCommands = commands }
            if let cwd = outcome.cwd, rt.workingDirectory != cwd { rt.workingDirectory = cwd }
            // El aviso de un turno que terminó no tapa lo que Codex está haciendo o pidiendo ahora.
            if outcome.status != nil, HeldTurnEnd.waits(after: rt.turnSignal) {
                rt.heldTurn = HeldTurnEnd(outcome, at: environment.now())
            } else {
                if outcome.status != nil { rt.heldTurn = nil }
                applyStatus(outcome, to: rt)
            }
            if let request = outcome.permissionRequest, rt.status == .attention { rt.pendingPermission = request }
            trackPermissions(event, in: rt)
            if let step = AgentStep(event) { rt.activity.apply(step, at: environment.now()) }
            refreshActivity(rt)
        }
    }

    /// Muestra lo que está haciendo el agente (la tarjeta, la ayuda de la pestaña). Puede usar varias
    /// herramientas por segundo: se ve un cambio por segundo como mucho, y el resto lo recoge `tick`.
    private func refreshActivity(_ rt: SessionRuntime) {
        let now = environment.now()
        let text = rt.activity.text(at: now)
        // Un reloj que se atrasó no la deja trabada.
        guard rt.status == .working, text != rt.activityText,
              !(0..<1).contains(now.timeIntervalSince(rt.activityShownAt)) else { return }
        rt.activityText = text
        rt.activityShownAt = now
    }

    /// Una señal que mandó el agente por su terminal (ver `AgentSignal`).
    func handle(_ signal: AgentSignal, from terminal: HiveTerminalView, session id: UUID) {
        // De una terminal que ya se reemplazó, o mientras se cierra o cambia de IA, no dice nada nuevo: que el
        // turno se frenó es porque lo estamos cerrando, y al reiniciar tiene que seguir pendiente.
        guard !isShuttingDown, let rt = runtimes[id], rt.terminal === terminal, rt.isRunning, !rt.isSwitchingAgent,
              !rt.isStopping, !rt.status.isStopping, signal.counts(for: rt.kind) else { return }
        let outcome = AgentEventInterpreter.interpret(signal, agent: rt.kind, status: rt.status, after: rt.turnSignal)
        rt.turnSignal = signal.state
        if signal.state != .blocked { rt.answeredAt = nil }
        // El turno sigue vivo: la tecla con la que quisiste cortarlo no lo frenó.
        if signal.state == .working || signal.state == .blocked { rt.manuallyInterrupted = false }
        if !signal.isStartup, signal.state != .idle { promptArrived(rt, outcome) }
        // Lo que pregunta al arrancar no toca lo pendiente: si estaba retomando una tarea, sigue a medias.
        applyStatus(outcome, to: rt, recordWork: !signal.isStartup)
        if rt.heldTurn?.heard(signal.state, at: environment.now()) == true { finishHeldTurn(rt) }
    }

    /// Codex terminó: lo que contó el aviso que estaba esperando vale ahora.
    private func finishHeldTurn(_ rt: SessionRuntime) {
        guard let held = rt.heldTurn else { return }
        rt.heldTurn = nil
        applyStatus(held.outcome, to: rt)
    }

    /// El agente confirmó que recibió un pedido, el que tenía al arrancar u otro.
    private func promptArrived(_ rt: SessionRuntime, _ outcome: AgentEventOutcome) {
        let id = rt.sessionId
        guard let session = sessionContext(id)?.session, let start = session.start, start.promptSent == true || start.arrived == true else { return }
        projects.updateSession(id) {
            $0.promptArrived()
            $0.workedHere()
        }
        scheduleSave()
        guard start.promptSent == true else { return }
        // Un Esc de antes no lo frenó: rechazó lo que preguntaba al arrancar.
        rt.manuallyInterrupted = false
        // Tardó y figuraba esperándote (ver `startStalled`): ya no. Desde «Trabajando», si lo primero que se sabe es
        // que terminó, también avisa.
        if rt.status == .waiting {
            setStatus(rt, .working, recordWork: false)
            markSeen(rt)
        }
        if rt.announcesStart, outcome.status == .working, !isOnScreen(id) {
            postNotification(id, body: String(localized: "Terminó la preparación de la rama: \(session.kind.label) ya empezó con tu pedido."), status: .working)
        }
        rt.announcesStart = false
    }

    static let startStalledNotice = String(localized: "Todavía no empezó con tu pedido: fijate qué pregunta")

    /// Salió con un pedido, quedó en silencio y no confirmó que lo recibió: puede estar preguntando algo al
    /// arrancar. Desde ese aviso no se responde, porque el Enter elegiría la opción marcada.
    private func startStalled(_ rt: SessionRuntime) {
        let text = Self.startStalledNotice
        setStatus(rt, .waiting, quiet: true)
        rt.statusNotice = text
        guard !isOnScreen(rt.sessionId) else { return }
        rt.unseen = true
        updateBadge()
        postNotification(rt.sessionId, body: text, status: .idle, label: rt.status.label(for: rt.kind))
    }

    /// Cambiaste los permisos adentro de la sesión (⇧Tab en Claude): al retomarla valen esos y no los que elegiste
    /// al crearla. Una segunda opinión sigue en solo lectura.
    private func keepPermissions(_ event: HiveEvent) {
        guard let start = sessionContext(event.sessionId)?.session.start, let chosen = start.permissions, start.secondOpinionOf == nil,
              let current = AgentPermissions(claudePayload: event.payload), current != chosen else { return }
        projects.updateSession(event.sessionId) { $0.start?.permissions = current }
        scheduleSave()
    }

    private func applyStatus(_ outcome: AgentEventOutcome, to rt: SessionRuntime, recordWork: Bool = true) {
        guard !rt.status.isStopping else {
            // Se está reiniciando: solo importa si le quedó algo a medias, para retomarlo.
            if let status = outcome.status { recordPendingWork(rt, status: status) }
            return
        }
        if outcome.status == .paused {
            pause(rt)
        } else if let status = outcome.status {
            rt.mayPass = outcome.mayPass
            // Que después de terminar figure quieto no lo deshace: solo volver a trabajar (ver `setStatus`).
            if outcome.endsTurn { rt.turnEndedAt = environment.now() }
            setStatus(rt, status, notify: outcome.notification, recordWork: recordWork)
        }
        if let change = outcome.quotaWait { quotaWaitChanged(change, in: rt) }
        // El permiso se resolvió solo: si era lo único sin ver, se van la marca y el aviso del sistema.
        if outcome.permissionSettled, rt.unseen, rt.unseenByPermission { markSeen(rt) }
    }

    /// Guarda una copia del transcript completo del agente en el historial de Hive, para que sobreviva
    /// aunque el agente borre sus archivos. Claude manda su `transcript_path`; Codex no, así que al
    /// terminar cada turno se busca su rollout. Leer y copiar el transcript corre fuera del hilo principal.
    func keepTranscript(_ event: HiveEvent, outcome: AgentEventOutcome, session: Session) {
        let history = self.history
        let sessionId = session.id
        let agent = session.kind
        if let transcript = outcome.transcript {
            history.recordTranscript(sessionId: sessionId, agent: agent, conversationId: transcript.conversationId,
                                     path: transcript.path, now: environment.now())
            let path = transcript.path
            Task.detached(priority: .utility) { history.archiveTranscript(sessionId: sessionId, agent: agent, path: path) }
        } else if event.source == "codex", event.payload["type"]?.string == "agent-turn-complete", outcome.status != nil,
                  let thread = outcome.agentSessionId ?? session.agentSessionId, !thread.isEmpty {
            let agents = environment.agents
            let now = environment.now()
            Task.detached(priority: .utility) {
                guard let rollout = agents.codexRolloutURL(thread) else { return }
                history.recordTranscript(sessionId: sessionId, agent: agent, conversationId: thread, path: rollout.path, now: now)
                history.archiveTranscript(sessionId: sessionId, agent: agent, path: rollout.path)
            }
        }
    }

    /// La primera vez que le pedís algo a un agente, la sesión toma ese nombre (si no la renombraste vos).
    func autoName(_ session: Session, prompt: String) {
        guard SessionTitle.canRename(session), let title = SessionTitle.from(prompt: prompt) else { return }
        projects.updateSession(session.id) { $0.name = title }
        scheduleSave()
    }

    /// Cambia el estado de una sesión. Si pasa a esperarte y no la estás mirando, la marca como
    /// pendiente y avisa con `body`. `quiet`: el cambio lo hiciste vos, no hay nada que avisar.
    func setStatus(_ rt: SessionRuntime, _ status: SessionStatus, notify body: String? = nil, quiet: Bool = false,
                   recordWork: Bool = true) {
        if recordWork { recordPendingWork(rt, status: status) }
        // Lo que pide, por qué se cortó o hasta cuándo está en pausa se ve en la tarjeta mientras dure;
        // un aviso nuevo lo reemplaza.
        let notice = status.isFailure || status == .attention || status == .paused ? body : nil
        if let notice { rt.statusNotice = notice }
        if status != .waiting { rt.turnEndedAt = nil }
        guard rt.status != status else { return }
        let before = rt.status
        rt.status = status
        if notice == nil { rt.statusNotice = nil }
        if status != .attention {
            rt.pendingPermission = nil
            rt.waitingPermissions = []
            withdrawPermissions(rt, .gone) { status != .working || $0.isAnnounced }
        }
        if status != .paused { rt.pause = nil }
        // Lo que hacía vale hasta que termina el turno: un permiso lo deja en el medio.
        if status != .working && status != .attention {
            rt.activity = AgentActivity()
            rt.activityText = nil
        }
        if status == .working {
            // Contestarle un permiso, o que salga de una pausa, no es un pedido nuevo.
            if rt.kind == .codex, before != .attention, before != .paused { requestBegan(rt) }
            rt.workingSince = environment.now()
            // Siguió sola: lo que dejó sin ver ya no te espera. Cuando termine, vuelve a contar.
            if rt.unseen { markSeen(rt) }
        } else if status.needsYou && !quiet {
            markUnseen(rt, notify: body)
        }
    }

    /// Te espera: si no la estás mirando, queda sin ver y avisa con `body`.
    private func markUnseen(_ rt: SessionRuntime, notify body: String?) {
        if !isOnScreen(rt.sessionId) {
            // Si ya había algo sin ver (una respuesta, por ejemplo), no es solo el pedido.
            rt.unseenByPermission = rt.status == .attention && (!rt.unseen || rt.unseenByPermission)
            rt.unseen = true
            // Lo de antes ya no es lo último que pasó.
            rt.news = nil
            if let body { postNotification(rt.sessionId, body: body, status: rt.status) }
        }
        updateBadge()
    }

    /// Cuánto puede tardar Codex en decir que siguió después de que le contestaste.
    static let answerGrace: TimeInterval = 3

    /// Le contestaste a Codex y te fuiste, pero sigue frenado: había otro pedido detrás, y ese no lo avisa.
    private func tickAnswered(_ rt: SessionRuntime, now: Date) {
        guard let answeredAt = rt.answeredAt, now.timeIntervalSince(answeredAt) >= Self.answerGrace else { return }
        rt.answeredAt = nil
        // Si la estás mirando, ya lo ves.
        guard !isOnScreen(rt.sessionId) else { return }
        let text = String(localized: "Sigue esperando que le respondas")
        rt.statusNotice = text
        markUnseen(rt, notify: text)
    }

    /// Cada segundo, la regla del silencio para los agentes que figuran trabajando. Con subagentes o un
    /// workflow en segundo plano la terminal puede quedar quieta mucho rato: ahí vale `BackgroundRule`.
    func tick() {
        guard !isShuttingDown else { return }
        let now = environment.now()
        syncPermissionDesk()
        for rt in runtimes.values where !rt.permissionOffers.isEmpty { withdrawPermissions(rt, .expired) { $0.expires <= now } }
        for rt in runtimes.values where !rt.kind.isAgent { tickTerminal(rt, now: now) }
        tickPauses(now: now)
        for rt in runtimes.values where rt.status == .attention { tickAnswered(rt, now: now) }
        defer {
            tickReviews(now: now)
            tickNight(now: now)
            tickRaces(now: now)
            updateNotes()
        }
        for rt in runtimes.values where rt.isRunning {
            if rt.heldTurn?.tick(at: now, signal: rt.turnSignal, lastOutput: rt.lastOutput) == true { finishHeldTurn(rt) }
        }
        for rt in runtimes.values where rt.kind.isAgent && rt.status == .working {
            refreshActivity(rt)
            if rt.backgroundAgents > 0 {
                guard BackgroundRule.expired(now: now, lastEvent: rt.lastEventAt) else { continue }
                rt.backgroundAgents = 0
                // El timeout significa «sin señales», no «terminó». Conserva el pendiente confirmado
                // por Stop; el próximo lanzamiento lo contrasta con el transcript y los hooks finales.
                setStatus(rt, .waiting, notify: BackgroundRule.expiredNotification, recordWork: false)
                continue
            }
            // Codex dice él mismo cuándo termina o se corta. Al despertar la Mac todavía no hay salida nueva, y él no
            // repite la señal: sacarlo de «Trabajando» lo dejaría así todo el turno.
            guard rt.turnSignal != .working else { continue }
            let verdict = SilenceRule.evaluate(now: now, workingSince: rt.workingSince, lastOutput: rt.lastOutput, hooksSeen: rt.hooksSeen)
            guard verdict.stopWorking else { continue }
            // Un Codex viejo no avisa nada: si estuvo un rato imprimiendo, pudo haber hecho el pedido. Claude y Grok
            // avisan que lo recibieron.
            if sessionContext(rt.sessionId)?.session.start?.promptSent == true, rt.kind != .codex || rt.hasSpoken || !verdict.notify {
                startStalled(rt)
            } else {
                setStatus(rt, .waiting, notify: verdict.notify ? String(localized: "Espera tu respuesta.") : nil)
            }
        }
    }

    /// Aviso del sistema, con el estado en el subtítulo. Tu turno y un corte se pueden responder desde el
    /// aviso; lo demás solo se abre (un agente recién lanzado puede estar preguntando si confiás en la carpeta).
    /// `label`: para decir en el subtítulo algo que el estado no cuenta.
    func postNotification(_ id: UUID, body: String, status: SessionStatus, label: String? = nil) {
        if heldNotifications != nil {
            heldNotifications?[id] = (body, status, label)
            return
        }
        guard let ctx = sessionContext(id), !isQuiet(id, status: status), !holdsNotice(id, status: status, body: body) else { return }
        let kind: NotificationKind = switch status {
        case .attention: .permission
        case .waiting, .failed: .turn
        default: .info
        }
        environment.notifier.post(sessionId: id,
                                  title: ctx.project.isScratch ? ctx.project.name : "\(ctx.project.name) › \(ctx.branch.name)",
                                  subtitle: "\(ctx.session.name) · \(label ?? status.label(for: ctx.session.kind))",
                                  body: body, kind: kind)
    }

    func updateBadge() {
        let count = runtimes.values.filter(\.unseen).count
        environment.setDockBadge(count > 0 ? "\(count)" : nil)
    }
}
