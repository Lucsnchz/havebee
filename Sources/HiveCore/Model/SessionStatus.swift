import Foundation

public enum SessionStatus: Equatable, Sendable {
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
        case .dormant: "Dormida"
        case .idle: kind.isAgent ? "Lista" : "Abierta"
        case .working: "Trabajando…"
        case .waiting: "Tu turno"
        case .attention: "Necesita permiso"
        case .failed: "Se cortó"
        case .paused: "En pausa"
        case .stopping(let restarting): restarting ? "Reiniciando…" : "Deteniendo…"
        case .crashed: "Se cerró sola"
        case .exited(let code): code == nil || code == 0 ? "Terminada" : "Terminada (código \(code!))"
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
