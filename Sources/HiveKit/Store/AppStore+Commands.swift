import AppKit
import HiveCore

/// Comandos del proyecto, MCP y diffs.
extension AppStore {
    // MARK: - Comandos del proyecto

    public func saveCommand(projectId: UUID, commandId: UUID?, name: String, command: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        projects.updateProject(projectId) { p in
            if let commandId, let i = p.commands.firstIndex(where: { $0.id == commandId }) {
                p.commands[i].name = name.isEmpty ? command : name
                p.commands[i].command = command
            } else {
                p.commands.append(ProjectCommand(name: name.isEmpty ? command : name, command: command))
            }
        }
        scheduleSave()
    }

    public func deleteCommand(projectId: UUID, commandId: UUID) {
        guard let index = project(projectId)?.commands.firstIndex(where: { $0.id == commandId }),
              let command = project(projectId)?.commands[index] else { return }
        projects.updateProject(projectId) { $0.commands.remove(at: index) }
        scheduleSave()
        offerUndo(String(localized: "Borraste el comando «\(command.name)»")) { [weak self] in
            // Vuelve al mismo lugar de la lista.
            self?.projects.updateProject(projectId) { p in
                guard !p.commands.contains(where: { $0.id == command.id }) else { return }
                p.commands.insert(command, at: min(index, p.commands.count))
            }
            self?.scheduleSave()
        }
    }

    /// Rama donde corre un comando si no se elige otra: la que está abierta, o la activa de la carpeta principal.
    public func defaultBranch(for project: Project) -> Branch? {
        switch selection {
        case .session(let id)?:
            if let ctx = sessionContext(id), ctx.project.id == project.id { return ctx.branch }
        case .branch(let id)?:
            if let ctx = branchContext(id), ctx.project.id == project.id { return ctx.branch }
        default:
            break
        }
        return project.mainBranch(head: mainHeads[project.id])
    }

    public func runningRun(commandId: UUID, branchId: UUID) -> CommandRun? {
        commandRuns.first { $0.commandId == commandId && $0.branchId == branchId && $0.running }
    }

    public func run(_ commandId: UUID, projectId: UUID, branchId: UUID? = nil) {
        guard let project = project(projectId),
              let command = project.commands.first(where: { $0.id == commandId }),
              let branch = branchId.flatMap({ id in project.branches.first { $0.id == id } }) ?? defaultBranch(for: project) else { return }
        if let existing = runningRun(commandId: commandId, branchId: branch.id) {
            showRun(existing.id)
            return
        }
        let dir = project.directory(for: branch)
        guard folderExists(dir, project: project, branch: branch, warnKey: command.id) else { return }
        // Ya terminó en esta rama: se vuelve a correr en la misma pestaña en lugar de abrir otra, con el
        // comando y la carpeta de ahora (el worktree se pudo mover, o la rama cambiar de nombre).
        if let finished = commandRuns.first(where: { $0.commandId == commandId && $0.branchId == branch.id }) {
            finished.name = command.name
            finished.command = command.command
            finished.directory = dir
            finished.branchName = branch.name
            tearDown(finished.terminal)
            start(finished)
            showRun(finished.id)
            return
        }
        let run = CommandRun(projectId: project.id, branchId: branch.id, branchName: branch.name, commandId: command.id,
                             name: command.name, command: command.command, directory: dir)
        start(run)
        commandRuns.append(run)
        showRun(run.id)
    }

    /// Corre un script suelto, sin comando guardado en el proyecto (por ejemplo, preparar un
    /// worktree nuevo). Se ve en la esquinita como cualquier comando. Devuelve el id del run, o nil
    /// si no encontró el proyecto, la rama o su carpeta.
    @discardableResult
    public func runScript(name: String, command: String, projectId: UUID, branchId: UUID,
                          environment extra: [String: String] = [:], quietly: Bool = false) -> UUID? {
        guard let project = project(projectId), let branch = project.branches.first(where: { $0.id == branchId }) else { return nil }
        let dir = project.directory(for: branch)
        let run = CommandRun(projectId: project.id, branchId: branch.id, branchName: branch.name, commandId: UUID(),
                             name: name, command: command, directory: dir, extraEnvironment: extra, isScript: true)
        guard folderExists(dir, project: project, branch: branch, warnKey: run.id) else { return nil }
        start(run)
        commandRuns.append(run)
        if !quietly { showRun(run.id) }
        return run.id
    }

    /// La terminal de un comando: con la letra y el tema elegidos en Ajustes, un punto más chica
    /// (va en la esquinita y en el popover de la barra de la sesión).
    static func makeCommandTerminal(defaults: UserDefaults = .standard) -> HiveTerminalView {
        let terminal = HiveTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300), scrollback: 5_000)
        TerminalTheme.apply(to: terminal, defaults: defaults, sizeDelta: -1)
        terminal.isCommandOutput = true
        return terminal
    }

    /// La terminal de un comando, con todo lo que se escucha de ella.
    func makeTerminal(for run: CommandRun) -> HiveTerminalView {
        let terminal = Self.makeCommandTerminal()
        let runId = run.id
        let events = TerminalEvents(onExit: { [weak self] terminal, code in self?.commandExited(runId, terminal: terminal, code: code) })
        terminal.processDelegate = events
        terminal.onCapturedDrag = { [weak self, weak terminal] in terminal.map { self?.explainSelection(in: $0) } }
        run.terminal = terminal
        run.events = events
        return terminal
    }

    func start(_ run: CommandRun) {
        run.running = true
        run.stopRequested = false
        run.exitCode = nil
        run.startedAt = environment.now()
        run.lastNote = nil
        let terminal = makeTerminal(for: run)
        // Uno distinto cada vez que se corre.
        keep(terminal, id: UUID(), note: note(of: run))
        let env = SessionEnvironment.base(inherited: environment.inheritedEnvironment, directory: run.directory, path: currentPATH)
            .merging(run.extraEnvironment) { _, extra in extra }
            .sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        // Shell interactivo de login: así carga nvm, aliases y lo que tengas en tu .zshrc.
        environment.processes.start(terminal, executable: environment.loginShell, args: ["-l", "-i", "-c", run.command],
                                    environment: env, directory: run.directory)
    }

    public func showRun(_ id: UUID) {
        dockRunId = id
        dockExpanded = true
    }

    public func stopRun(_ id: UUID) {
        guard let run = commandRuns.first(where: { $0.id == id }), run.running, let terminal = run.terminal else { return }
        run.stopRequested = true
        // Como apretar Ctrl+C; si no termina en el plazo de gracia, lo cortamos (el `zsh -i` de un
        // comando compuesto ignora SIGTERM: hangUp manda SIGHUP y, si hace falta, SIGKILL).
        terminal.sendInput([3])
        DispatchQueue.main.asyncAfter(deadline: .now() + environment.stopGrace) { [weak run, weak terminal] in
            MainActor.assumeIsolated {
                // Solo si sigue siendo la misma terminal: si lo reiniciaste mientras tanto, el nuevo no se toca.
                guard let run, let terminal, run.terminal === terminal, run.running else { return }
                terminal.hangUp()
            }
        }
    }

    /// Corta y cierra los comandos que cumplen la condición (al quitar su rama o su proyecto).
    func stopRuns(where predicate: (CommandRun) -> Bool) {
        for run in commandRuns where predicate(run) { closeRun(run.id) }
    }

    public func restartRun(_ id: UUID) {
        guard let run = commandRuns.first(where: { $0.id == id }) else { return }
        tearDown(run.terminal)
        start(run)
    }

    public func closeRun(_ id: UUID) {
        guard let index = commandRuns.firstIndex(where: { $0.id == id }) else { return }
        tearDown(commandRuns[index].terminal)
        commandRuns.remove(at: index)
        if dockRunId == id { dockRunId = commandRuns.last?.id }
        if commandRuns.isEmpty { dockExpanded = false }
    }

    func commandExited(_ runId: UUID, terminal: HiveTerminalView, code: Int32?) {
        // Ignoramos avisos de una terminal vieja que ya reemplazamos al reiniciar.
        guard let run = commandRuns.first(where: { $0.id == runId }), run.terminal === terminal else { return }
        run.running = false
        run.exitCode = code
        guard !isShuttingDown, let branchId = preparationRuns.first(where: { $0.value == runId })?.key,
              !removingBranches.contains(branchId) else { return }
        preparationEnded(branchId, run: run)
    }

    /// Terminó de preparar un worktree. Si estás en esa rama, abre la primera sesión; si no, la lanza de
    /// fondo y avisa: no te saca de donde estás ni se lleva lo que venías escribiendo.
    private func preparationEnded(_ branchId: UUID, run: CommandRun) {
        guard let ctx = branchContext(branchId) else { return }
        let isQuiet = isQuietAtNight(branch: ctx.branch)
        guard run.exitCode == 0 else {
            // En la rama ya se ve que quedó pendiente, con «Reintentar».
            if !run.stopRequested, !isQuiet, !(environment.isAppActive() && selection == .branch(branchId)) {
                postNotification(about: ctx, subtitle: String(localized: "La preparación no terminó"),
                                 body: String(localized: "La rama y sus archivos están guardados. Mirá qué falló y volvé a intentar."))
            }
            return
        }
        projects.updateBranch(branchId) { $0.setupCommand = nil; $0.setupFirstSession = nil; $0.setupFirstStart = nil }
        preparationRuns[branchId] = nil
        scheduleSave()
        // El aviso de un intento anterior que falló ya no vale.
        environment.notifier.clear(branchId)
        let firstSession = ctx.branch.setupFirstSession
        let firstStart = ctx.branch.setupFirstStart
        if isViewing(ctx.branch) {
            showNotice(String(localized: "«\(ctx.branch.name)» está listo para usar"))
            if let firstSession { requestNewSession(branchId: branchId, kind: firstSession, start: firstStart) }
        } else if let firstSession, let branch = branchContext(branchId)?.branch {
            openInBackground(firstSession, start: firstStart, in: branch)
        } else if !isQuiet {
            postNotification(about: ctx, subtitle: String(localized: "Lista para usar"), body: String(localized: "Terminó la preparación de la rama."))
        }
    }

    /// Aviso del sistema sobre una rama; al tocarlo, la abre.
    private func postNotification(about ctx: (project: Project, branch: Branch), subtitle: String, body: String) {
        environment.notifier.post(sessionId: ctx.branch.id, title: "\(ctx.project.name) › \(ctx.branch.name)",
                                  subtitle: subtitle, body: body, kind: .info)
    }

    func retryPreparation(_ branchId: UUID, quietly: Bool = false) {
        guard let ctx = branchContext(branchId), let command = ctx.branch.setupCommand,
              let path = ctx.branch.worktreePath, !removingBranches.contains(branchId) else { return }
        if let runId = preparationRuns[branchId], let run = commandRuns.first(where: { $0.id == runId }) {
            if !run.running { restartRun(runId) }
            if !quietly { showRun(runId) }
            return
        }
        if let runId = runScript(name: String(localized: "Preparar \(ctx.branch.name)"), command: command, projectId: ctx.project.id, branchId: branchId,
                                 environment: ProjectScripts.environment(rootPath: ctx.project.path, worktreePath: path, branch: ctx.branch.name), quietly: quietly) {
            preparationRuns[branchId] = runId
        }
    }

    public func commandSuggestions(for project: Project) -> [CommandSuggestions.Suggestion] {
        CommandSuggestions.detect(projectPath: project.path, existing: project.commands,
                                  herd: HerdSites.parse(configRoot: HerdSites.defaultRoot(home: environment.home)))
    }

    // MARK: - MCP

    public func saveMCP(_ server: MCPServer, replacing oldName: String?, projectId: UUID) {
        guard let project = project(projectId) else { return }
        do {
            try MCPConfig.upsert(server, replacing: oldName, dir: project.path)
            mcpVersion += 1
        } catch {
            alert = AppAlert(title: String(localized: "No pude guardar .mcp.json"), message: error.localizedDescription)
        }
    }

    public func removeMCP(_ name: String, projectId: UUID) {
        guard let project = project(projectId) else { return }
        let removed = MCPConfig.load(dir: project.path).first { $0.name == name }
        do {
            try MCPConfig.remove(name, dir: project.path)
            mcpVersion += 1
            if let removed {
                offerUndo(String(localized: "Quitaste el MCP «\(name)»")) { [weak self] in self?.saveMCP(removed, replacing: nil, projectId: projectId) }
            }
        } catch {
            alert = AppAlert(title: String(localized: "No pude guardar .mcp.json"), message: error.localizedDescription)
        }
    }

    // MARK: - Diff

    public func openDiff(directory: String, status: GitStatus, change: GitChange, staged: Bool) {
        diffTarget = DiffTarget.make(directory: directory, status: status, change: change, staged: staged)
    }
}
