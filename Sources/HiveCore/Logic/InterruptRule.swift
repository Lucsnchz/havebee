import Foundation

/// Lo que corta el proceso de una sesión.
public enum SessionInterruption: Sendable, CaseIterable {
    /// Archivarla (⌘W, la X de la pestaña, «Archivar»).
    case archive
    /// Reiniciarla (⌘R, «Reiniciar»).
    case restart
    /// Detenerla (⌘., «Detener»).
    case stop
    case switchAgent
}

/// El diálogo que pide confirmar antes de cortar algo que está en curso.
public struct InterruptConfirmation: Equatable, Sendable {
    public let title: String
    public let message: String
    /// «Archivar igual», «Reiniciar igual» o «Detener igual».
    public let actionTitle: String
}

/// Cuándo hay que preguntar antes de cortar una sesión. Es una sola regla para el menú «Sesión», el
/// sidebar, las pestañas de la vista compacta, la barra de la sesión y los atajos (⌘W, ⌘R y ⌘.).
public enum InterruptRule {
    /// Pregunta si cortarla rompe algo en curso: un agente que trabaja o que espera permiso (en los dos
    /// casos está a mitad de una herramienta) o que está en pausa con una tarea a medias, o una Terminal
    /// con un proceso en primer plano que no es el shell esperando en el prompt (`npm run dev`, un build,
    /// un `composer install`).
    /// `foregroundJob`: el nombre de ese proceso ("" si no se sabe), o nil si no hay ninguno.
    public static func needsConfirmation(status: SessionStatus, isAgent: Bool, foregroundJob: String?) -> Bool {
        if status.isExited || status.isStopping || status == .dormant { return false }
        if isAgent { return status == .working || status == .attention || status == .paused }
        return foregroundJob != nil
    }

    /// Para el diálogo de eliminar una sesión (que ya es una confirmación): con la misma regla, avisa
    /// qué se corta si está en algo. nil si no hay nada en curso.
    public static func removalNote(status: SessionStatus, isAgent: Bool, foregroundJob: String?) -> String? {
        guard needsConfirmation(status: status, isAgent: isAgent, foregroundJob: foregroundJob) else { return nil }
        if isAgent {
            return switch status {
            case .attention: "Está esperando tu permiso: se corta lo que estaba haciendo."
            case .paused: "Está en pausa por el límite de uso: no va a seguir cuando se libere."
            default: "Está trabajando: se corta lo que está haciendo."
            }
        }
        let job = foregroundJob ?? ""
        return job.isEmpty ? "Tiene un proceso corriendo: se corta." : "«\(job)» está corriendo: se corta."
    }

    /// El diálogo para confirmar `action`, o nil si se puede cortar sin preguntar.
    public static func confirmation(for action: SessionInterruption, sessionName name: String, isAgent: Bool,
                                    status: SessionStatus, foregroundJob: String?) -> InterruptConfirmation? {
        guard needsConfirmation(status: status, isAgent: isAgent, foregroundJob: foregroundJob) else { return nil }
        // En pausa, seguir con otra IA es justamente la salida, y al reiniciarla se retoma la tarea.
        if status == .paused, action == .switchAgent || action == .restart { return nil }
        let actionTitle = switch action {
        case .archive: "Archivar igual"
        case .restart: "Reiniciar igual"
        case .stop: "Detener igual"
        case .switchAgent: "Cambiar de IA igual"
        }
        if isAgent {
            let verb = switch action {
            case .archive: "la archivás"
            case .restart: "la reiniciás"
            case .stop: "la detenés"
            case .switchAgent: "cambiás de IA"
            }
            let (title, what) = switch status {
            case .attention: ("«\(name)» necesita permiso",
                              "Está esperando tu permiso a mitad de lo que estaba haciendo. Si \(verb), se corta.")
            case .paused: ("«\(name)» está en pausa",
                           "Llegó al límite de uso con una tarea a medias. Si \(verb), no va a seguir sola cuando se libere.")
            default: ("«\(name)» está trabajando", "Si \(verb), se corta lo que está haciendo.")
            }
            let saved = switch action {
            case .archive: "La conversación queda guardada y la podés restaurar."
            case .restart: "La conversación queda guardada y se retoma al arrancar."
            case .stop: "La conversación queda guardada y la podés reanudar."
            case .switchAgent: "El historial queda guardado y se comparte con la nueva IA."
            }
            // ⌘. y ⌘R son reflejos («cancelar», «recargar»): lo que casi siempre se quiere es frenar el turno.
            let tip = action == .archive ? nil
                : "Para \(status == .paused ? "cancelar solo la espera" : "frenar solo este turno"), apretá Esc en la terminal."
            return InterruptConfirmation(title: title, message: [what, saved, tip].compactMap { $0 }.joined(separator: " "),
                                         actionTitle: actionTitle)
        }
        let job = foregroundJob ?? ""
        let title = job.isEmpty ? "Hay un proceso corriendo en «\(name)»" : "«\(job)» está corriendo en «\(name)»"
        let message = switch action {
        case .archive: "Si la archivás, se corta. «Deshacer» devuelve la pestaña, pero no el proceso."
        case .restart: "Si reiniciás la terminal, se corta."
        case .stop: "Si la detenés, se corta junto con la terminal."
        case .switchAgent: "Si cambiás de IA, se corta."
        }
        // Como el Esc de los agentes: con ⌘. o ⌘R casi siempre se quería cortar solo ese proceso.
        let tip = action == .archive ? nil
            : "Para cortar solo \(job.isEmpty ? "ese proceso" : "«\(job)»") y seguir en la terminal, apretá Ctrl+C."
        return InterruptConfirmation(title: title, message: [message, tip].compactMap { $0 }.joined(separator: " "),
                                     actionTitle: actionTitle)
    }
}
