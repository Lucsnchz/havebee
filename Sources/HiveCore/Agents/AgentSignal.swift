import Foundation

/// Lo que el programa de la terminal dice de sí mismo con la señal OSC 7501. Es la única forma en que
/// Codex avisa que pide permiso o que se cortó (su `notify` solo cuenta los turnos terminados, y mientras espera hace
/// parpadear el título, así que tampoco queda en silencio). Claude y Grok avisan con sus hooks.
public struct AgentSignal: Equatable, Sendable {
    public enum State: String, Codable, Sendable, CaseIterable { case idle, working, done, blocked, error }
    /// Qué necesita de vos cuando está frenado.
    public enum Need: Sendable { case permission, question, auth }

    public let app: String
    public let state: State
    public let need: Need?
    public let message: String?
    /// Lo que Codex pregunta al arrancar, antes de abrir la charla (si confiás en la carpeta, si querés
    /// actualizar): frenado mientras espera, y quieto cuando ya le contestaste.
    public let isStartup: Bool

    /// El mensaje lo escribe un programa de afuera: se limpia acá, así nadie lo muestra crudo.
    public init(app: String, state: State, need: Need? = nil, message: String? = nil, isStartup: Bool = false) {
        self.app = app
        self.state = state
        self.need = need
        self.message = AgentEventInterpreter.summary(message.map(Self.clean), limit: 120)
        self.isStartup = isStartup
    }

    /// Sin caracteres de control ni invisibles: los que cambian la dirección del texto podrían hacer
    /// que se lea otra cosa.
    static func clean(_ text: String) -> String {
        let hidden: Set<Unicode.GeneralCategory> = [.control, .format, .privateUse, .surrogate, .unassigned]
        return String(String.UnicodeScalarView(text.unicodeScalars.map {
            hidden.contains($0.properties.generalCategory) ? " " : $0
        }))
    }
}

extension AgentSignal {
    /// Solo se le hace caso a Codex en una sesión de Codex: a Claude y Grok los siguen sus hooks, y la
    /// señal repetiría o pisaría lo que ya dijeron.
    public func counts(for agent: SessionKind) -> Bool { agent == .codex && app == "codex" }
}

extension AgentEventInterpreter {
    /// Qué cambia en una sesión de `agent` con esa señal.
    /// - Parameter previous: la señal anterior. Codex avisa solo cuando algo cambia.
    public static func interpret(_ signal: AgentSignal, agent: SessionKind, status: SessionStatus,
                                 after previous: AgentSignal.State?) -> AgentEventOutcome {
        var outcome = AgentEventOutcome()
        guard signal.counts(for: agent) else { return outcome }
        switch signal.state {
        case .blocked:
            outcome.status = .attention
            outcome.notification = signal.isStartup ? startupQuestion : blockedText(signal)
        case .working:
            outcome.status = .working
            outcome.permissionSettled = status == .attention
        case .done:
            // El aviso de que terminó, con la respuesta, llega por `notify`. Acá solo se sabe que ya no
            // espera el permiso.
            guard status == .attention else { break }
            outcome.status = .working
            outcome.permissionSettled = true
        case .idle where signal.isStartup:
            guard status == .attention else { break }
            outcome.status = .idle
            outcome.permissionSettled = true
        case .idle:
            // Frenaste el turno o rechazaste lo que pedía. Después de uno que terminó o falló solo dice que
            // ya lo viste.
            if previous == .working || previous == .blocked { outcome.status = .waiting }
        case .error:
            // No manda `notify`: sin esto quedaba «Trabajando» hasta que la regla del silencio decía
            // «Espera tu respuesta.», como si hubiera terminado bien. (Uno que cortaste vos queda en `idle`.)
            outcome.status = .failed
            outcome.mayPass = true
            outcome.notification = signal.message.map { String(localized: "Un error frenó el turno: \($0)") } ?? stopFailureText("unknown")
        }
        return outcome
    }

    static let startupQuestion = String(localized: "Te pregunta algo antes de empezar")

    private static func blockedText(_ signal: AgentSignal) -> String {
        let detail = signal.message.map { ": \($0)" } ?? ""
        return switch signal.need {
        case .permission: signal.message.map { String(localized: "Pide permiso: \($0)") } ?? permissionNotification
        case .question: String(localized: "Te hace una pregunta\(detail)")
        case .auth: String(localized: "Necesita que inicies sesión\(detail)")
        case nil: String(localized: "Necesita que le respondas para seguir\(detail)")
        }
    }
}
