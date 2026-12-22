import Foundation
import HiveCore

/// Las sesiones de Terminal: qué están corriendo y qué terminó.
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
        if let finished = rt.longCommand.observe(current, now: now, isWatched: isFocused(rt.sessionId), lastKey: rt.lastKey,
                                                 watch: environment.watchExit),
           environment.settings().notifiesLongCommands {
            commandFinished(finished, in: rt)
        }
    }

    private func commandFinished(_ command: LongCommandRule.Finished, in rt: SessionRuntime) {
        rt.unseen = true
        updateBadge()
        let name = command.label.map { "«\($0)»" } ?? "Un comando"
        let time = RelativeTime.elapsed(command.duration)
        let (label, body) = switch command.ending {
        case .code(let code) where code != 0: ("Falló", "\(name) salió con el código \(code) después de \(time).")
        case .signal: ("Se cortó", "\(name) se cortó después de \(time).")
        case .code, .unknown: ("Terminó", "\(name) tardó \(time).")
        }
        postNotification(rt.sessionId, body: body, status: .idle, label: label)
    }
}
