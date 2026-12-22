import Foundation
import HiveCore

/// Las sesiones de Terminal: qué están corriendo.
extension AppStore {
    /// Una vez por segundo, qué hay en primer plano.
    func tickTerminal(_ rt: SessionRuntime) {
        let current = rt.terminal.flatMap(environment.foregroundCommand)
        // Recién a la segunda mirada: un `ls` no le cambia el nombre a la pestaña. Entre dos comandos
        // seguidos (`npm ci && npm run build`) queda el anterior.
        let command = current?.group == rt.foreground?.group ? current?.label : (current == nil ? nil : rt.runningCommand)
        if rt.runningCommand != command { rt.runningCommand = command }
        rt.foreground = current
    }
}
