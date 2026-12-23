import AppKit
import HiveCore

/// Lo que Havebee le deja anotado al guardián de cada terminal, para seguir como estaba cuando vuelva.
///
/// La puede leer otra versión de Havebee (se actualizó mientras tanto): lo que no entienda le falta, y nada más.
struct TerminalNote: Codable, Equatable {
    struct SessionPart: Codable, Equatable {
        var id: UUID
        var kind: SessionKind
        var status: SessionStatus = .idle
        var statusNotice: String?
        var unseen = false
        var unseenByPermission = false
        var news: SessionNews?
        var pendingPermission: PermissionRequestKey?
        var waitingPermissions: [WaitingPermission] = []
        var pause: UsagePause?
        var turnSignal: AgentSignal.State?
        var hooksSeen = false
        var manuallyInterrupted = false
        var turnEndedAt: Date?
        var announcesStart = false
        var backgroundAgents = 0
        var backgroundCommands = 0
        var workingSince: Date?
        var workingDirectory: String?
        var draft = PromptDraft()

        init(id: UUID, kind: SessionKind) {
            self.id = id
            self.kind = kind
        }
    }

    struct CommandPart: Codable, Equatable {
        var projectId: UUID
        var branchId: UUID
        var branchName: String
        var commandId: UUID
        var name: String
        var command: String
        var directory: String
        var isScript: Bool
        var startedAt: Date
        var stopRequested = false
        /// Prepara la rama.
        var prepares = false
        /// Lo que se le agrega a su entorno, para volver a correrlo igual.
        var environment: [String: String] = [:]
    }

    /// Cómo se llama, para el ícono de la barra de menú (ver `GuardedWork`).
    var label: String?
    var session: SessionPart?
    var command: CommandPart?
    var screen = TerminalScreen()

    var data: Data? { try? JSONEncoder().encode(self) }

    init(label: String? = nil, session: SessionPart? = nil, command: CommandPart? = nil, screen: TerminalScreen = TerminalScreen()) {
        self.label = label
        self.session = session
        self.command = command
        self.screen = screen
    }

    init?(_ data: Data?) {
        guard let data, let note = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = c.lenient(.label)
        session = c.lenient(.session)
        command = c.lenient(.command)
        screen = c.lenient(.screen) ?? TerminalScreen()
    }
}

extension TerminalNote.SessionPart {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), kind: try c.decode(SessionKind.self, forKey: .kind))
        status = c.lenient(.status) ?? .idle
        statusNotice = c.lenient(.statusNotice)
        unseen = c.lenient(.unseen) ?? false
        unseenByPermission = c.lenient(.unseenByPermission) ?? false
        news = c.lenient(.news)
        pendingPermission = c.lenient(.pendingPermission)
        waitingPermissions = c.lenient(.waitingPermissions) ?? []
        pause = c.lenient(.pause)
        turnSignal = c.lenient(.turnSignal)
        hooksSeen = c.lenient(.hooksSeen) ?? false
        manuallyInterrupted = c.lenient(.manuallyInterrupted) ?? false
        turnEndedAt = c.lenient(.turnEndedAt)
        announcesStart = c.lenient(.announcesStart) ?? false
        backgroundAgents = c.lenient(.backgroundAgents) ?? 0
        backgroundCommands = c.lenient(.backgroundCommands) ?? 0
        workingSince = c.lenient(.workingSince)
        workingDirectory = c.lenient(.workingDirectory)
        draft = c.lenient(.draft) ?? PromptDraft()
    }
}

extension TerminalNote.CommandPart {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(projectId: try c.decode(UUID.self, forKey: .projectId), branchId: try c.decode(UUID.self, forKey: .branchId),
                  branchName: c.lenient(.branchName) ?? "", commandId: try c.decode(UUID.self, forKey: .commandId),
                  name: c.lenient(.name) ?? "", command: c.lenient(.command) ?? "", directory: c.lenient(.directory) ?? "",
                  isScript: c.lenient(.isScript) ?? false, startedAt: c.lenient(.startedAt) ?? Date(),
                  stopRequested: c.lenient(.stopRequested) ?? false, prepares: c.lenient(.prepares) ?? false,
                  environment: c.lenient(.environment) ?? [:])
    }
}

private extension KeyedDecodingContainer {
    /// Lo que falta o no se entiende es nil: no se lleva puesto a lo demás.
    func lenient<T: Decodable>(_ key: Key) -> T? { (try? decodeIfPresent(T.self, forKey: key)) ?? nil }
}

/// Las terminales que siguen cuando Havebee se cierra.
extension AppStore {
    /// Deja la terminal a cargo del guardián, si está prendido. Va antes de arrancar el programa.
    func keep(_ terminal: HiveTerminalView, id: UUID, note: TerminalNote) {
        guard environment.settings().keepsAgentsRunning, let access = environment.guardian else { return }
        terminal.keeper = HiveTerminalView.Keeper(access: access, id: id, note: note.data)
    }

    /// Qué sigue cuando Havebee se cierra, de lo que está a cargo del guardián.
    public enum Leaving: Sendable {
        case nothing
        /// Lo que está haciendo algo. Lo demás se cierra, y vuelve al abrirlo como siempre.
        case busy
        /// Todo: cada terminal queda como estaba. Para volver enseguida.
        case everything
    }

    /// Un reinicio no corta nada, con el ajuste prendido.
    var leavingOnRestart: Leaving { environment.settings().keepsAgentsRunning ? .everything : .nothing }

    func stays(_ rt: SessionRuntime, leaving: Leaving) -> Bool {
        guard leaving != .nothing, rt.terminal?.outlivesHavebee == true else { return false }
        return leaving == .everything || isBusy(rt)
    }

    func stays(_ run: CommandRun, leaving: Leaving) -> Bool {
        leaving != .nothing && run.running && run.terminal?.outlivesHavebee == true
    }

    /// Está haciendo algo, o a mitad de algo que te pregunta.
    func isBusy(_ rt: SessionRuntime) -> Bool {
        guard rt.isRunning, !rt.isStopping else { return false }
        guard rt.kind.isAgent else { return rt.runningJob != nil }
        return [.working, .attention, .paused].contains(rt.status) || rt.backgroundCommands > 0 || rt.backgroundAgents > 0
            || (rt.status == .waiting && rt.statusNotice == Self.startStalledNotice)
    }

    func note(of rt: SessionRuntime) -> TerminalNote {
        var part = TerminalNote.SessionPart(id: rt.sessionId, kind: rt.kind)
        part.status = rt.status
        part.statusNotice = rt.statusNotice
        part.unseen = rt.unseen
        part.unseenByPermission = rt.unseenByPermission
        part.news = rt.news
        part.pendingPermission = rt.pendingPermission
        part.waitingPermissions = rt.waitingPermissions
        part.pause = rt.pause
        part.turnSignal = rt.turnSignal
        part.hooksSeen = rt.hooksSeen
        part.manuallyInterrupted = rt.manuallyInterrupted
        part.turnEndedAt = rt.turnEndedAt
        part.announcesStart = rt.announcesStart
        part.backgroundAgents = rt.backgroundAgents
        part.backgroundCommands = rt.backgroundCommands
        part.workingSince = rt.workingSince
        part.workingDirectory = rt.workingDirectory
        part.draft = rt.draft
        return TerminalNote(label: sessionContext(rt.sessionId)?.session.name, session: part, screen: rt.terminal?.screen ?? TerminalScreen())
    }

    func note(of run: CommandRun) -> TerminalNote {
        let part = TerminalNote.CommandPart(projectId: run.projectId, branchId: run.branchId, branchName: run.branchName, commandId: run.commandId,
                                            name: run.name, command: run.command, directory: run.directory, isScript: run.isScript,
                                            startedAt: run.startedAt, stopRequested: run.stopRequested, prepares: preparationRuns[run.branchId] == run.id,
                                            environment: run.extraEnvironment)
        return TerminalNote(label: run.name, command: part, screen: run.terminal?.screen ?? TerminalScreen())
    }

    /// Una vez por segundo, y al salir. Si Havebee se corta, se vuelve a lo de hace un instante.
    func updateNotes() {
        for rt in runtimes.values {
            guard let terminal = rt.terminal, terminal.outlivesHavebee else { continue }
            send(note(of: rt), to: terminal, last: &rt.lastNote)
        }
        for run in commandRuns {
            guard let terminal = run.terminal, terminal.outlivesHavebee else { continue }
            send(note(of: run), to: terminal, last: &run.lastNote)
        }
    }

    private func send(_ note: TerminalNote, to terminal: HiveTerminalView, last: inout TerminalNote?) {
        guard note != last, let data = note.data else { return }
        last = note
        terminal.note(data)
    }

    /// Lo que contesta un guardián cuando Havebee vuelve.
    private enum Roll: Sendable {
        case sessions([GuardianSession])
        /// Tarda: puede tener cualquiera.
        case silent
        /// Se fue recién, o no es de los nuestros.
        case nobody

        init(_ connect: () throws -> Int32, trust: GuardianTrust, timeout: TimeInterval) {
            do {
                self = .sessions(try GuardianConnection.sessions(of: connect, trust: trust, timeout: timeout))
            } catch {
                self = (error as? POSIXError)?.code == .ETIMEDOUT ? .silent : .nobody
            }
        }
    }

    /// Al abrir Havebee: vuelve a cada terminal que siguió mientras no estaba. Lo que no se sabe si sigue, o se está
    /// cerrando, espera para lanzarse (ver `awaitingGuardian`).
    func returnToGuarded(discardsUnknown: Bool) {
        guard let access = environment.guardian else { return }
        let all = Set(runtimes.keys)
        var pending: [(connect: @Sendable () throws -> Int32, waits: Set<UUID>, isSilent: Bool)] = []
        /// Devuelve las que siguen esperando a ese guardián.
        @MainActor func settle(_ roll: Roll, _ connect: @escaping @Sendable () throws -> Int32, isFirst: Bool) -> Set<UUID> {
            guard case .sessions(let sessions) = roll else { return [] }
            if isFirst {
                for session in sessions where session.isClosing != true && !returnTo(session, access: access, connect: connect) && discardsUnknown {
                    let isAgent = TerminalNote(session.note).map { $0.session?.kind.isAgent ?? ($0.command == nil) } ?? true
                    GuardianConnection.discard(session.id, letsItSave: isAgent, trust: access.trust, connect: connect)
                }
            }
            return Set(sessions.filter { $0.isClosing == true }.compactMap { TerminalNote($0.note)?.session?.id })
        }
        for connect in access.running() {
            let roll = Roll(connect, trust: access.trust, timeout: 1)
            if case .silent = roll { pending.append((connect, all, true)) } else {
                let closing = settle(roll, connect, isFirst: true)
                if !closing.isEmpty { pending.append((connect, closing, false)) }
            }
        }
        guard !pending.isEmpty else {
            Task.detached(priority: .background) { access.removeUnused() }
            return
        }
        awaitingGuardian = pending.reduce(into: []) { $0.formUnion($1.waits) }
        hasSilentGuardian = pending.contains(where: \.isSilent)
        let deadline = Date().addingTimeInterval(Self.guardianPatience)
        Task { [weak self] in
            while !pending.isEmpty, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(200))
                let connects = pending.map(\.connect)
                let rolls = await Task.detached(priority: .userInitiated) { connects.map { Roll($0, trust: access.trust, timeout: 2) } }.value
                guard let self, !isShuttingDown else { return }
                for (index, roll) in rolls.enumerated() {
                    if case .silent = roll { continue }
                    pending[index].waits = settle(roll, connects[index], isFirst: pending[index].isSilent)
                    pending[index].isSilent = false
                }
                pending.removeAll { $0.waits.isEmpty }
                awaitingGuardian = pending.reduce(into: []) { $0.formUnion($1.waits) }
                if !pending.contains(where: \.isSilent) { allGuardiansAnswered() }
            }
            self?.awaitingGuardian = []
            self?.allGuardiansAnswered()
            Task.detached(priority: .background) { access.removeUnused() }
        }
    }

    private func allGuardiansAnswered() {
        guard hasSilentGuardian else { return }
        hasSilentGuardian = false
        if hasStarted, !isShuttingDown { watchEvents() }
    }

    /// Cuánto se espera a un guardián que no contesta, o a lo que está cerrando.
    private static let guardianPatience: TimeInterval = 20

    /// Ya se leyó lo que avisaron mientras Havebee no estaba: ahora sí se cuenta cuáles terminaron.
    func releaseExits() {
        let exits = heldExits ?? []
        heldExits = nil
        exits.forEach { $0() }
    }

    /// Devuelve false si no es de nadie.
    private func returnTo(_ guarded: GuardianSession, access: GuardianAccess, connect: @escaping @Sendable () throws -> Int32) -> Bool {
        guard let note = TerminalNote(guarded.note) else { return false }
        let keeper = HiveTerminalView.Keeper(access: access, id: guarded.id, note: guarded.note)
        if let part = note.session {
            guard let ctx = sessionContext(part.id), let rt = runtimes[part.id], rt.terminal == nil, ctx.session.kind == part.kind else { return false }
            let terminal = makeTerminal(for: ctx, runtime: rt)
            restore(part, to: rt, launchId: guarded.id)
            rt.lastNote = note
            if heldExits == nil, watcher == nil { heldExits = [] }
            terminal.capturesStartupOutput = part.kind == .codex && !rt.hasSpoken
            terminal.returnTo(guarded, screen: note.screen, signal: part.turnSignal, keeper: keeper, connect: connect)
            return true
        }
        if let part = note.command {
            guard let ctx = branchContext(part.branchId), ctx.project.id == part.projectId else { return false }
            let run = CommandRun(projectId: part.projectId, branchId: part.branchId, branchName: part.branchName, commandId: part.commandId,
                                 name: part.name, command: part.command, directory: part.directory, extraEnvironment: part.environment, isScript: part.isScript)
            let terminal = makeTerminal(for: run)
            run.running = true
            run.startedAt = part.startedAt
            run.stopRequested = part.stopRequested
            run.lastNote = note
            commandRuns.append(run)
            if dockRunId == nil { dockRunId = run.id }
            if part.prepares, ctx.branch.setupCommand != nil { preparationRuns[part.branchId] = run.id }
            terminal.returnTo(guarded, screen: note.screen, keeper: keeper, connect: connect)
            return true
        }
        return false
    }

    private func restore(_ part: TerminalNote.SessionPart, to rt: SessionRuntime, launchId: UUID) {
        rt.launchId = launchId
        // Si se estaba lanzando o cerrando, eso lo dice ella al volver.
        rt.status = part.status == .dormant || part.status.isExited ? .idle : part.status
        rt.isStopping = part.status.isStopping
        rt.statusNotice = part.statusNotice
        rt.unseen = part.unseen
        rt.unseenByPermission = part.unseenByPermission
        rt.news = part.news
        rt.pendingPermission = part.pendingPermission
        rt.waitingPermissions = part.waitingPermissions
        rt.pause = part.pause
        rt.turnSignal = part.turnSignal
        rt.hooksSeen = part.hooksSeen
        rt.manuallyInterrupted = part.manuallyInterrupted
        rt.turnEndedAt = part.turnEndedAt
        rt.announcesStart = part.announcesStart
        rt.backgroundAgents = part.backgroundAgents
        rt.backgroundCommands = part.backgroundCommands
        rt.workingSince = part.workingSince
        rt.workingDirectory = part.workingDirectory
        rt.draft = part.draft
        // El silencio se cuenta desde ahora: no se sabe cuándo fue lo último que escribió.
        rt.lastOutput = environment.now()
        rt.lastEventAt = environment.now()
    }
}
