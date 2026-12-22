import Foundation

/// Una línea sobre qué pasa en una sesión, para la ayuda de su pestaña: el estado y, si se sabe, qué está
/// haciendo, qué pide, por qué se cortó o qué respondió.
public enum SessionHint {
    /// `home`: el nombre de la computadora donde vive, si no es esta.
    public static func text(for session: Session, status: SessionStatus, notice: String?, doing: String?, home: String?) -> String {
        if status == .dormant {
            if let home { return String(localized: "Está en \(home)") }
            if session.sentAway != nil { return String(localized: "Está en tu otro dispositivo") }
            if session.wasInterrupted(status: status) {
                return session.pendingWork?.onlyIfAsked == true ? String(localized: "Quedó a mitad de una tarea: sigue si tocás «Retomar» en el Inicio") : String(localized: "Quedó a mitad de una tarea: sigue al abrirla")
            }
        }
        let label = status.label(for: session.kind)
        let detail: String? = switch status {
        case .working: doing
        case .waiting: notice ?? session.lastMessage
        default: notice
        }
        guard let detail = detail.flatMap({ AgentEventInterpreter.summary($0, limit: 140) }) else { return label }
        return "\(label.trimmingCharacters(in: ["…"])): \(detail)"
    }
}
