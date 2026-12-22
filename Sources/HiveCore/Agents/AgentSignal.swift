import Foundation

/// Lo que el programa de la terminal dice de sí mismo con la señal OSC 7501. Es la única forma en que
/// Codex avisa que pide permiso o que se cortó (su `notify` solo cuenta los turnos terminados, y mientras espera hace
/// parpadear el título, así que tampoco queda en silencio). Claude y Grok avisan con sus hooks.
public struct AgentSignal: Equatable, Sendable {
    public enum State: Sendable, CaseIterable { case idle, working, done, blocked, error }
    /// Qué necesita de vos cuando está frenado.
    public enum Need: Sendable { case permission, question, auth }

    public let app: String
    public let state: State
    public let need: Need?
    public let message: String?

    /// El mensaje lo escribe un programa de afuera: se limpia acá, así nadie lo muestra crudo.
    public init(app: String, state: State, need: Need? = nil, message: String? = nil) {
        self.app = app
        self.state = state
        self.need = need
        self.message = AgentEventInterpreter.summary(message.map(Self.clean), limit: 120)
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

extension AgentEventInterpreter {
    /// Qué cambia en una sesión de `agent` con esa señal. Solo se le hace caso a Codex en una sesión de
    /// Codex: a Claude y Grok los siguen sus hooks, y la señal repetiría o pisaría lo que ya dijeron.
    /// - Parameter interrupted: la cortaste con Esc o Ctrl+C; un «trabajando» o un error atrasados no
    ///   cambian nada: ya te toca a vos.
    public static func interpret(_ signal: AgentSignal, agent: SessionKind, status: SessionStatus,
                                 interrupted: Bool = false) -> AgentEventOutcome {
        var outcome = AgentEventOutcome()
        guard agent == .codex, signal.app == "codex" else { return outcome }
        switch signal.state {
        case .blocked:
            outcome.status = .attention
            outcome.notification = blockedText(signal)
        case .working:
            guard !interrupted else { break }
            outcome.status = .working
            outcome.permissionSettled = status == .attention
        case .done:
            // El aviso de que terminó, con la respuesta, llega por `notify`. Acá solo se sabe que ya no
            // espera el permiso.
            guard status == .attention else { break }
            outcome.status = .working
            outcome.permissionSettled = true
        case .idle:
            // Rechazaste el pedido y el turno quedó ahí.
            if status == .attention { outcome.status = .waiting }
        case .error:
            // No manda `notify`: sin esto quedaba «Trabajando» hasta que la regla del silencio decía
            // «Espera tu respuesta.», como si hubiera terminado bien.
            guard !interrupted else { break }
            outcome.status = .failed
            outcome.notification = signal.message.map { "Un error frenó el turno: \($0)" } ?? stopFailureText("unknown")
        }
        return outcome
    }

    private static func blockedText(_ signal: AgentSignal) -> String {
        let detail = signal.message.map { ": \($0)" } ?? ""
        return switch signal.need {
        case .permission: signal.message.map { "Pide permiso: \($0)" } ?? permissionNotification
        case .question: "Te hace una pregunta\(detail)"
        case .auth: "Necesita que inicies sesión\(detail)"
        case nil: "Necesita que le respondas para seguir\(detail)"
        }
    }
}
