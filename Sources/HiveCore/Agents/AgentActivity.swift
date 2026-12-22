import Foundation

/// Un paso del agente principal. Claude y Grok los cuentan con sus hooks; Codex y Gemini, no.
public enum AgentStep: Equatable, Sendable {
    /// Empezó un turno. Con qué, si se sabe.
    case turn(String?)
    /// Empezó a usar una herramienta.
    case started(id: String, text: String)
    case finished(id: String)
    /// Se resolvió la tanda entera: lo que rechazaste no avisa que terminó.
    case settled

    /// nil si el evento no dice nada de lo que hace el agente principal. Los de sus subagentes no cuentan:
    /// él sigue en lo suyo (casi siempre, esperándolos).
    public init?(_ event: HiveEvent) {
        let payload = event.payload
        func text(_ keys: String...) -> String? {
            keys.lazy.compactMap { payload[$0]?.string }.first { !$0.isEmpty }
        }
        guard event.source == "claude" || event.source == "grok", !Self.isFromSubagent(payload) else { return nil }
        let tool = text("tool_name", "toolName")
        // Sin id (versiones viejas), alcanza con el nombre.
        let id = text("tool_use_id", "toolUseId") ?? tool ?? ""
        switch event.name {
        case "UserPromptSubmit":
            self = .turn(Self.turnText(text("prompt", "userPrompt", "user_prompt"), source: text("source")))
        case "PreToolUse":
            guard let doing = ToolAction(tool: tool, input: payload["tool_input"] ?? payload["toolInput"])?.doing else { return nil }
            self = .started(id: id, text: doing)
        // Grok no avisa el fin de la tanda, pero sí de cada una que los permisos no dejan correr.
        case "PostToolUse", "PostToolUseFailure", "PermissionDenied":
            self = .finished(id: id)
        case "PostToolBatch":
            self = .settled
        default:
            return nil
        }
    }

    /// Los hooks que corren dentro de un subagente traen su `agent_id` (Claude) o su `subagentType` (Grok).
    static func isFromSubagent(_ payload: JSONValue) -> Bool {
        ["agent_id", "agentId", "subagent_id", "subagentId", "subagentType"].contains { payload[$0]?.string?.isEmpty == false }
    }

    private static func turnText(_ prompt: String?, source: String?) -> String? {
        guard let prompt else { return nil }
        if InterruptedWork.isPrompt(prompt) { return String(localized: "Retomando lo que quedó a medias") }
        // Los mensajes automáticos (una tarea que terminó, un recordatorio) no los escribiste vos.
        guard source == nil || source == "user" else { return nil }
        return AgentEventInterpreter.summary(AgentSignal.clean(prompt), limit: 100).map { String(localized: "Tu pedido: \($0)") }
    }
}

/// Qué está haciendo el agente principal, en una línea: la herramienta que corre, tu pedido si todavía no
/// usó ninguna, o que está pensando.
public struct AgentActivity: Equatable, Sendable {
    public static let thinking = String(localized: "Pensando…")
    /// Cuánto se sigue mostrando una herramienta que ya terminó. Muchas duran un instante, y un comando
    /// que terminó hace minutos no se puede ver como si siguiera corriendo.
    public static let linger: TimeInterval = 3

    private struct Tool: Equatable, Sendable {
        let id: String
        let text: String
    }

    /// Las que corren a la vez, en el orden en que empezaron.
    private var running: [Tool] = []
    private var last: String?
    private var finishedAt: Date?

    public init() {}

    public mutating func apply(_ step: AgentStep, at now: Date) {
        switch step {
        case .turn(let text):
            running = []
            last = text ?? Self.thinking
            finishedAt = nil
        case .started(let id, let text):
            running.removeAll { $0.id == id }
            running.append(Tool(id: id, text: text))
        case .finished(let id):
            guard let index = running.firstIndex(where: { $0.id == id }) else { return }
            let tool = running.remove(at: index)
            if running.isEmpty { ended(tool, at: now) }
        case .settled:
            if let tool = running.last { ended(tool, at: now) }
            running = []
        }
    }

    private mutating func ended(_ tool: Tool, at now: Date) {
        last = tool.text
        finishedAt = now
    }

    /// nil si todavía no contó nada.
    public func text(at now: Date) -> String? {
        if let tool = running.last { return tool.text }
        if let finishedAt, now.timeIntervalSince(finishedAt) >= Self.linger { return Self.thinking }
        return last
    }
}
