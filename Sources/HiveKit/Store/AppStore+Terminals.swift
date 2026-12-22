import Foundation
import HiveCore

/// Las sesiones de Terminal: qué están corriendo, qué terminó y cómo seleccionar.
extension AppStore {
    /// Una vez por segundo, qué hay en primer plano.
    func tickTerminal(_ rt: SessionRuntime, now: Date) {
        let current = rt.terminal.flatMap(environment.foregroundCommand)?.updating(rt.foreground)
        // Recién a la segunda mirada: un `ls` no le cambia el nombre a la pestaña. Entre dos comandos
        // seguidos (`npm ci && npm run build`) queda el anterior.
        let command = current?.group == rt.foreground?.group ? current?.label : (current == nil ? nil : rt.runningCommand)
        if rt.runningCommand != command { rt.runningCommand = command }
        rt.foreground = current
        // Cerrar la sesión también corta lo que corría: eso no es una novedad.
        guard rt.isRunning, !rt.isStopping, !rt.status.isStopping else {
            rt.longCommand = LongCommandRule()
            return
        }
        if let finished = rt.longCommand.observe(current, now: now, isWatched: isOnScreen(rt.sessionId), lastKey: rt.lastKey,
                                                 lastInterrupt: rt.lastInterrupt, watch: environment.watchExit),
           environment.settings().notifiesLongCommands {
            commandFinished(finished, in: rt)
        }
    }

    private func commandFinished(_ command: LongCommandRule.Finished, in rt: SessionRuntime) {
        let name = command.label.map(NameList.quoted) ?? String(localized: "Un comando")
        let time = RelativeTime.elapsed(command.duration)
        // `text`: lo mismo para la tarjeta y la ayuda de la pestaña, que no tienen subtítulo.
        let failed: Bool
        let (label, body, text): (String, String, String)
        switch command.ending {
        case .code(let code) where code != 0:
            failed = true
            (label, body, text) = (String(localized: "Falló"), String(localized: "\(name) salió con el código \(code) después de \(time)."), String(localized: "\(name) falló con el código \(code) después de \(time)."))
        case .signal:
            failed = true
            (label, body, text) = (String(localized: "Se cortó"), String(localized: "\(name) se cortó después de \(time)."), String(localized: "\(name) se cortó después de \(time)."))
        case .code, .unknown:
            failed = false
            (label, body, text) = (String(localized: "Terminó"), String(localized: "\(name) tardó \(time)."), String(localized: "\(name) terminó en \(time)."))
        }
        rt.unseen = true
        rt.news = SessionNews(text: text, date: environment.now(), failed: failed)
        updateBadge()
        postNotification(rt.sessionId, body: body, status: .idle, label: label)
    }

    /// Quisiste seleccionar y el programa se quedó con el mouse. Se dice una vez por programa mientras
    /// Havebee está abierto; con un agente abierto en la terminal, no.
    func explainSelection(in terminal: HiveTerminalView) {
        let program = environment.foregroundCommand(terminal)?.label?.split(separator: " ").first.map(String.init)
        guard !SessionKind.allCases.contains(where: { $0.binary != nil && $0.binary == program }),
              // No le saca el lugar a «Deshacer»: queda para la próxima.
              undoAction == nil, explainedSelection.insert(program ?? "").inserted else { return }
        showNotice(program.map { String(localized: "«\($0)» usa el mouse. Para seleccionar texto, arrastrá con ⇧.") }
                   ?? String(localized: "Este programa usa el mouse. Para seleccionar texto, arrastrá con ⇧."))
    }
}
