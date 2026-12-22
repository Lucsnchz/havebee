import AppKit
import HiveCore

/// Cargar y guardar el estado, y cerrar todo al salir.
extension AppStore {
    // MARK: - Persistencia

    func load() {
        // Con el estado sin leer no se sabe de quién es cada terminal que siguió: se dejan como están.
        var isComplete = false
        switch stateStore.load(now: environment.now()) {
        case .loaded(let state):
            projects = state.projects
            selection = state.selection
            pairs = state.pairs ?? [:]
            dropBrokenPairs()
            lastSessionByProject = state.lastSessions ?? [:]
            expanded = Set(state.expanded)
            // La rama de cada carpeta principal se guarda para no leer git al arrancar; la primera
            // revisión de `start()` la corrige si cambió.
            mainHeads = state.mainHeads ?? [:]
            isComplete = true
        case .empty:
            break
        case .corrupted(let backup):
            alert = AppAlert(title: String(localized: "Tu estado anterior estaba dañado"),
                             message: String(localized: "Quedó una copia en \(backup.path). Havebee arrancó de cero."),
                             actionTitle: String(localized: "Mostrar en Finder"), cancelTitle: "OK",
                             action: { NSWorkspace.shared.activateFileViewerSelecting([backup]) })
        case .unreadable(let reason):
            // Mejor no guardar nada que pisar un estado que quizás está bien.
            persistenceBlocked = true
            let file = stateStore.file
            alert = AppAlert(title: String(localized: "No pude leer tu estado"),
                             message: String(localized: "\(reason)\n\nPara no pisarlo, Havebee no va a guardar nada de lo que cambies. Revisá el archivo y volvé a abrir Havebee:\n\(file.path)"),
                             actionTitle: String(localized: "Mostrar en Finder"), cancelTitle: "OK",
                             action: { NSWorkspace.shared.activateFileViewerSelecting([file]) })
        }
        for i in projects.indices {
            var project = projects[i]
            AppearanceDefaults.apply(to: &project, others: projects, logos: environment.logos)
            projects[i] = project
        }
        projects.ensureScratch(home: environment.home.path)
        readSecondOpinions()
        mainHeads = mainHeads.filter { id, _ in projects.contains { $0.id == id && !$0.isScratch } }
        for p in projects {
            for s in p.allSessions { runtimes[s.id] = SessionRuntime(sessionId: s.id, kind: s.kind) }
        }
        returnToGuarded(discardsUnknown: isComplete)
        reconcileInterruptedWork()
    }

    func scheduleSave() {
        saveWork?.cancel()
        guard environment.saveDelay > 0 else {
            saveNow()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + environment.saveDelay, execute: work)
    }

    public func saveNow() {
        saveWork?.cancel()
        guard !persistenceBlocked else { return }
        let state = HiveState(projects: projects, selection: selection, expanded: Array(expanded), lastSessions: lastSessionByProject,
                              mainHeads: mainHeads, pairs: pairs.isEmpty ? nil : pairs)
        do {
            try stateStore.save(state)
            saveFailed = false
            accountSyncChanged()
        } catch {
            // Se avisa una vez; si vuelve a andar y después falla de nuevo, se avisa otra vez.
            guard !saveFailed else { return }
            saveFailed = true
            alert = AppAlert(title: String(localized: "No pude guardar tu estado"),
                             message: String(localized: "\(error.localizedDescription)\n\nLo que cambies ahora se puede perder al cerrar Havebee."))
        }
    }

    /// `leaving`: lo que sigue sin Havebee.
    public func shutdown(leaving: Leaving = .nothing) {
        guard !isShuttingDown else { return }
        if leaving != .nothing { updateNotes() }
        let staying = Set(runtimes.values.filter { stays($0, leaving: leaving) }.map(\.sessionId))
        let stayingRuns = Set(commandRuns.filter { stays($0, leaving: leaving) }.map(\.id))
        isShuttingDown = true
        saveNow()
        for (id, rt) in runtimes {
            rt.isSwitchingAgent = false
            rt.isLaunching = false
            guard let terminal = rt.terminal else { continue }
            if staying.contains(id) { terminal.leaveRunning() } else {
                terminal.finishForQuit(grace: rt.kind.isAgent ? environment.agentStopGrace : 1, letsItSave: rt.kind.isAgent)
            }
        }
        for run in commandRuns where run.running {
            if stayingRuns.contains(run.id) { run.terminal?.leaveRunning() } else { run.terminal?.finishForQuit(grace: 1, letsItSave: false) }
        }
        watcher?.stop()
        syncPermissionDesk()
        timers.forEach { $0.invalidate() }
        stopAccountSync()
    }
}
