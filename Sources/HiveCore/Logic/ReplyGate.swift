/// Si a una sesión se le puede contestar sin abrirla, o por qué no. Solo cuando terminó su turno o se cortó:
/// en cualquier otro momento el Enter podría contestar algo que no viste.
public enum ReplyGate: Equatable, Sendable {
    case open
    /// No hay un agente corriendo.
    case closed
    case permission
    case paused
    case working
    /// Recién abierto, puede estar preguntando si confiás en la carpeta.
    case starting
    /// Lo que le dejaste escrito en la terminal se mandaría pegado a la respuesta.
    case unsent
    /// Este agente no avisa cuando pide permiso (Gemini, un Codex viejo, o sin sus hooks): «Tu turno» puede ser eso.
    case unsure

    /// `running`: hay un agente corriendo. `tellsPermission`: ya avisó algo por su cuenta en esta ejecución.
    public init(status: SessionStatus, running: Bool, tellsPermission: Bool, hasUnsentText: Bool) {
        guard running, !status.isExited, !status.isStopping else {
            self = .closed
            return
        }
        self = switch status {
        case .attention: .permission
        case .paused: .paused
        case .working: .working
        case .waiting, .failed: tellsPermission ? (hasUnsentText ? .unsent : .open) : .unsure
        default: .starting
        }
    }

    /// Por qué no; nil si se puede.
    public var reason: String? {
        switch self {
        case .open: nil
        case .closed: String(localized: "No está abierta")
        case .permission: String(localized: "Pide permiso: contestalo en la sesión")
        case .paused: String(localized: "Está en pausa por el límite de uso")
        case .working: String(localized: "Está trabajando")
        case .starting: String(localized: "Recién se abrió: empezá en la sesión")
        case .unsent: String(localized: "Tiene algo a medio escribir en la terminal")
        case .unsure: String(localized: "No avisa si está pidiendo permiso: contestalo en la sesión")
        }
    }
}
