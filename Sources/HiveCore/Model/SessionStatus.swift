import Foundation

public enum SessionStatus: Codable, Equatable, Sendable {
    /// Todavía no se lanzó en esta ejecución de la app.
    case dormant
    /// Proceso corriendo, sin actividad del agente todavía.
    case idle
    case working
    /// El agente terminó su turno: te toca a vos.
    case waiting
    /// El agente necesita permiso o una respuesta para seguir.
    case attention
    /// El turno se cortó por un error (el servicio caído, la cuenta vencida): hay que reintentar.
    case failed
    /// Claude llegó al límite de uso: espera a que se libere (ver `UsagePause`). No te pide nada.
    case paused
    case exited(Int32?)
    /// La detuviste o la reiniciaste y el proceso todavía no terminó.
    case stopping(restarting: Bool)
    /// El agente se cerró solo mientras trabajaba o te esperaba (ver `AgentExit`).
    case crashed(Int32?)

    public func label(for kind: SessionKind) -> String {
        switch self {
        case .dormant: String(localized: "Dormida")
        case .idle: kind.isAgent ? String(localized: "Lista") : String(localized: "Abierta")
        case .working: String(localized: "Trabajando…")
        case .waiting: String(localized: "Tu turno")
        case .attention: String(localized: "Necesita permiso")
        case .failed: String(localized: "Se cortó")
        case .paused: String(localized: "En pausa")
        case .stopping(let restarting): restarting ? String(localized: "Reiniciando…") : String(localized: "Deteniendo…")
        case .crashed: String(localized: "Se cerró sola")
        case .exited(let code): code == nil || code == 0 ? String(localized: "Terminada") : String(localized: "Terminada (código \(code!))")
        }
    }

    /// El proceso terminó, bien o mal.
    public var isExited: Bool {
        switch self {
        case .exited, .crashed: true
        default: false
        }
    }

    /// Se está cerrando porque lo pediste vos: lo que diga el agente mientras tanto ya no cambia nada.
    public var isStopping: Bool {
        if case .stopping = self { return true }
        return false
    }

    /// Algo salió mal: el turno se cortó por un error o el agente se cerró solo. Va en rojo.
    public var isFailure: Bool {
        if case .crashed = self { return true }
        return self == .failed
    }

    /// Estados que te esperan a vos (se avisa si no lo estás mirando).
    public var needsYou: Bool { self == .waiting || self == .attention || isFailure }
}
