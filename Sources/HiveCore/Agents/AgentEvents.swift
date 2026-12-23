import Foundation

/// Un aviso de un agente (hook de Claude o notify de Codex) que escribió `hive-event`.
public struct HiveEvent: Equatable, Sendable {
    public let sessionId: UUID
    public let source: String
    public let name: String
    public let payload: JSONValue
    /// Identifica el proceso que avisó, para descartar hooks tardíos después de cambiar de IA.
    public let launchId: UUID?
    /// Cuándo avisó, si se sabe.
    public var date: Date?

    public init(sessionId: UUID, source: String, name: String, payload: JSONValue = .object([:]), launchId: UUID? = nil) {
        self.sessionId = sessionId
        self.source = source
        self.name = name
        self.payload = payload
        self.launchId = launchId
    }

    /// Formato del archivo `.evt`: una línea "<sesión>\t<origen>\t<evento>" y después el JSON.
    public static func parse(_ text: String) -> HiveEvent? {
        let parts = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = parts.first else { return nil }
        let header = first.split(separator: "\t").map(String.init)
        guard header.count >= 3, let id = UUID(uuidString: header[0]) else { return nil }
        let payload = parts.count > 1 ? (JSONValue.parse(String(parts[1])) ?? .object([:])) : .object([:])
        return HiveEvent(sessionId: id, source: header[1], name: header[2], payload: payload,
                         launchId: header.count > 3 ? UUID(uuidString: header[3]) : nil)
    }
}

/// La herramienta que pidió permiso (PermissionRequest de Claude). Mientras el diálogo está abierto,
/// otras herramientas que corren en paralelo pueden terminar: sus hooks no sacan a la sesión de
/// «Necesita permiso».
public struct PermissionRequestKey: Codable, Equatable, Sendable {
    public let toolName: String
    public let input: JSONValue?
    /// El subagente que pidió permiso (`agent_id`); nil si lo pidió el agente principal.
    public let agentId: String?

    public init(toolName: String, input: JSONValue?, agentId: String? = nil) {
        self.toolName = toolName
        self.input = input
        self.agentId = agentId
    }

    /// La de un hook de Claude (`tool_name`, `tool_input` y, en un subagente, `agent_id`).
    public init(payload: JSONValue) {
        let agent = payload["agent_id"]?.string ?? ""
        self.init(toolName: payload["tool_name"]?.string ?? "", input: payload["tool_input"], agentId: agent.isEmpty ? nil : agent)
    }

    /// Si una tanda resuelta (PostToolBatch) incluye este pedido: del mismo agente, y con la misma
    /// herramienta entre sus `tool_calls`. Ahí el pedido ya se aprobó, se rechazó o se venció.
    public func isResolved(byBatch payload: JSONValue) -> Bool {
        let agent = payload["agent_id"]?.string ?? ""
        guard (agent.isEmpty ? nil : agent) == agentId else { return false }
        return (payload["tool_calls"]?.array ?? []).contains { matches($0) }
    }

    /// Si un aviso de Claude cuenta que este pedido ya no espera: la herramienta corrió, o se resolvió su tanda.
    public func isSettled(by event: HiveEvent) -> Bool {
        switch event.name {
        case "PostToolUse", "PostToolUseFailure":
            // Otro agente puede correr lo mismo: eso no contesta el de este.
            Self(payload: event.payload).agentId == agentId && matches(event.payload)
        case "PostToolBatch": isResolved(byBatch: event.payload)
        default: false
        }
    }

    /// Herramientas que esperan tu respuesta y vuelven con la entrada cambiada: AskUserQuestion le
    /// suma tus `answers` y en ExitPlanMode podés editar el plan antes de aprobarlo. Nunca corren de
    /// a varias en paralelo, así que alcanza con el nombre.
    static let answeredByYou: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    /// Si un hook de herramienta es de la misma que pidió permiso. Si falta la entrada en alguno de
    /// los dos, alcanza con el nombre. Una aprobación puede devolver la entrada con campos de más
    /// (`updatedInput`): sigue siendo la misma si conserva todos los del pedido.
    public func matches(_ payload: JSONValue) -> Bool {
        guard (payload["tool_name"]?.string ?? "") == toolName else { return false }
        guard let input, let other = payload["tool_input"] else { return true }
        if Self.answeredByYou.contains(toolName) { return true }
        if input == other { return true }
        guard let asked = input.object, let ran = other.object else { return false }
        return asked.allSatisfy { ran[$0.key] == $0.value }
    }
}

/// Lo que hay que hacer con una sesión después de un evento.
public struct AgentEventOutcome: Equatable, Sendable {
    /// Nuevo estado (nil: no cambia).
    public var status: SessionStatus?
    /// Texto del aviso si la sesión pasa a esperarte y no la estás mirando.
    public var notification: String?
    /// El turno se cortó por algo que suele pasar solo: vale la pena pedirle que siga.
    public var mayPass = false
    /// El agente dijo que terminó su turno. Quedarse quieto, frenar con Esc o que se libere un límite no es terminar.
    public var endsTurn = false
    /// Nuevo ID de conversación del agente (cambia con /clear o /new).
    public var agentSessionId: String?
    /// Mensajes para el historial, en orden.
    public var history: [(role: HistoryEntry.Role, text: String)]
    /// Resumen de la última respuesta, para la tarjeta de la sesión.
    public var reply: String?
    /// Si hubo actividad del usuario o del agente (para "hace cuánto se usó").
    public var touchesActivity: Bool
    /// Transcript completo de la conversación (`transcript_path` de Claude), para guardarlo en Hive.
    public var transcript: (conversationId: String, path: String)?
    /// La herramienta que acaba de pedir permiso (el store la recuerda mientras siga en «Necesita permiso»).
    public var permissionRequest: PermissionRequestKey?
    /// El pedido de permiso se resolvió sin vos (se venció o lo rechazó un control automático).
    public var permissionSettled = false
    /// En pausa por el límite de uso: Claude ya no va a seguir solo. La tarea sigue pendiente.
    public var quotaWait: QuotaWaitChange?
    /// Subagentes o workflows que siguen trabajando con el agente principal quieto (nil: no cambia).
    /// El Stop dice cuántos quedan; un turno nuevo del agente principal lo vuelve a 0.
    public var backgroundAgents: Int?
    /// Comandos en segundo plano (tests, un build, un servidor) que siguen corriendo al terminar el turno
    /// (nil: no cambia). Si la sesión se corta antes de que terminen, el turno queda pendiente.
    public var backgroundCommands: Int?
    /// La carpeta donde está trabajando el agente principal (cambia si se pasa a otro worktree).
    public var cwd: String?

    public init(status: SessionStatus? = nil, notification: String? = nil, agentSessionId: String? = nil,
                history: [(role: HistoryEntry.Role, text: String)] = [], reply: String? = nil, touchesActivity: Bool = false,
                transcript: (conversationId: String, path: String)? = nil) {
        self.status = status
        self.notification = notification
        self.agentSessionId = agentSessionId
        self.history = history
        self.reply = reply
        self.touchesActivity = touchesActivity
        self.transcript = transcript
    }

    public static func == (a: AgentEventOutcome, b: AgentEventOutcome) -> Bool {
        a.status == b.status && a.notification == b.notification && a.agentSessionId == b.agentSessionId
            && a.history.map(\.role) == b.history.map(\.role) && a.history.map(\.text) == b.history.map(\.text)
            && a.mayPass == b.mayPass && a.endsTurn == b.endsTurn && a.reply == b.reply && a.touchesActivity == b.touchesActivity
            && a.transcript?.conversationId == b.transcript?.conversationId && a.transcript?.path == b.transcript?.path
            && a.permissionRequest == b.permissionRequest && a.permissionSettled == b.permissionSettled
            && a.quotaWait == b.quotaWait
            && a.backgroundAgents == b.backgroundAgents
            && a.backgroundCommands == b.backgroundCommands && a.cwd == b.cwd
    }
}

/// Traduce los eventos de los agentes a cambios de estado. Sin efectos: el store aplica el resultado.
public enum AgentEventInterpreter {
    public static let defaultNotification = String(localized: "Terminó. Es tu turno.")
    public static let permissionNotification = String(localized: "Necesita tu permiso para seguir.")

    /// - Parameter isSubagentThread: si un thread de Codex es de un subagente (sus eventos se ignoran).
    /// - Parameter pendingPermission: la herramienta que pidió permiso, si la sesión sigue esperándolo.
    /// - Parameter inBackground: el agente principal terminó su turno, pero sus subagentes o un
    ///   workflow siguen trabajando (la sesión figura trabajando hasta que Claude retome).
    public static func interpret(_ event: HiveEvent, status: SessionStatus, agentSessionId: String?,
                                 isSubagentThread: (String) -> Bool = { _ in false },
                                 pendingPermission: PermissionRequestKey? = nil,
                                 inBackground: Bool = false) -> AgentEventOutcome {
        guard !CodexInternalTurn.isCompletion(event) else { return AgentEventOutcome() }
        var outcome = AgentEventOutcome()
        let payload = event.payload
        // Dentro de un subagente, los hooks traen `agent_id`: no dicen nada del agente principal.
        let fromSubagent = !(payload["agent_id"]?.string ?? "").isEmpty
        // Con el diálogo de permiso abierto, otra herramienta que corría en paralelo puede arrancar o
        // terminar: eso no responde el pedido.
        let otherToolWhileAsking = status == .attention && event.source == "claude"
            && ["PreToolUse", "PostToolUse", "PostToolUseFailure"].contains(event.name)
            && payload["is_interrupt"]?.asBool != true
            && pendingPermission.map { !$0.matches(payload) } == true
        if otherToolWhileAsking { return outcome }
        switch (event.source, event.name) {
        case ("claude", "SessionStart"):
            // Cambia con /clear: guardamos el nuevo para reanudar la conversación correcta.
            if let id = payload["session_id"]?.string, id != agentSessionId { outcome.agentSessionId = id }
            if let source = payload["source"]?.string, source == "clear" || source == "compact" {
                outcome.history = [(.marker, "/\(source)")]
            }
            outcome.transcript = transcript(payload, agentSessionId: agentSessionId)
        case ("claude", "UserPromptSubmit"):
            outcome.status = .working
            outcome.backgroundAgents = 0
            outcome.backgroundCommands = 0
            let source = payload["source"]?.string ?? "user"
            if source == "user" {
                outcome.touchesActivity = true
                if let prompt = payload["prompt"]?.string { outcome.history = [(.user, prompt)] }
            } else if let prompt = payload["prompt"]?.string {
                // Mensajes automáticos (tareas en segundo plano, /loop, recordatorios): no los escribiste vos.
                outcome.history = [(.system, prompt)]
            }
        case ("claude", "PreToolUse"), ("claude", "PostToolUse"):
            // Un subagente usando herramientas solo confirma que sigue trabajando; nunca te saca de tu turno.
            if !fromSubagent || status == .working { outcome.status = .working }
            // El agente principal volvió a trabajar: ya no es solo trabajo en segundo plano.
            if !fromSubagent {
                outcome.backgroundAgents = 0
                outcome.backgroundCommands = 0
            }
        case ("claude", "PostToolUseFailure"):
            if payload["is_interrupt"]?.asBool == true {
                // Lo cortaste con Esc: te toca a vos, y ya lo estás mirando.
                if !fromSubagent {
                    outcome.status = .waiting
                    outcome.backgroundCommands = 0
                }
            } else if !fromSubagent || status == .working {
                outcome.status = .working
            }
        case ("claude", "PermissionRequest"):
            outcome.status = .attention
            outcome.permissionRequest = PermissionRequestKey(payload: payload)
            outcome.notification = permissionText(toolName: payload["tool_name"]?.string, input: payload["tool_input"],
                                                  cwd: payload["cwd"]?.string)
        case ("claude", "PostToolBatch"):
            // Se resolvió una tanda de herramientas antes de que el agente siga. Si el permiso pendiente
            // era de esa tanda, ya no te espera: un pedido que se venció o que rechazó un control
            // automático no deja otra señal (su herramienta no corre y vos no tocaste nada).
            guard status == .attention, let pendingPermission, pendingPermission.isResolved(byBatch: payload) else { break }
            outcome.status = .working
            outcome.permissionSettled = true
        case ("claude", "Notification"):
            let type = payload["notification_type"]?.string ?? ""
            let message = payload["message"]?.string ?? ""
            // Fuera de la pausa ya es viejo: le escribiste o cancelaste la espera.
            if status == .paused { outcome.quotaWait = QuotaWaitChange(notificationType: type) }
            switch notificationEffect(type: type, message: message) {
            case .attention:
                // Si ya pedía permiso (por ejemplo, por PermissionRequest), no hay nada nuevo que avisar.
                guard status != .attention else { break }
                outcome.status = .attention
                outcome.notification = message.isEmpty ? permissionNotification : message
            case .idle:
                // "Claude está esperando tu respuesta" después de un rato sin actividad. Con subagentes o
                // un workflow trabajando en segundo plano todavía no te toca.
                guard status == .working, !inBackground else { break }
                outcome.status = .waiting
                outcome.notification = message.isEmpty ? nil : message
            case .informative:
                break
            }
        case ("claude", "Stop"):
            let full = payload["last_assistant_message"]?.string
            if let full { outcome.history = [(.assistant, full)] }
            outcome.reply = summary(full)
            outcome.touchesActivity = true
            let work = BackgroundWork.parse(payload["background_tasks"])
            outcome.backgroundAgents = work.agents
            outcome.backgroundCommands = work.others
            if work.agents > 0 {
                // Lanzó subagentes o un workflow en segundo plano: siguen trabajando y Claude retoma solo
                // cuando terminan. Todavía no te toca, así que no hay aviso.
                outcome.status = .working
            } else {
                // Un shell o un monitor en segundo plano (un servidor, por ejemplo) puede no terminar nunca.
                outcome.status = .waiting
                outcome.endsTurn = true
                outcome.notification = work.total > 0 ? backgroundText(work.total) : (outcome.reply ?? defaultNotification)
            }
            outcome.transcript = transcript(payload, agentSessionId: agentSessionId)
        case ("claude", "StopFailure"):
            // El turno terminó por un error de la API: sin Stop, así que hace falta que hagas algo. Acá
            // `last_assistant_message` es el texto del error, no algo que haya dicho Claude: no se guarda.
            let error = errorCode(payload["error"])
            outcome.history = [(.marker, "\(stopFailureMarker) \(error)")]
            outcome.touchesActivity = true
            outcome.backgroundAgents = 0
            outcome.backgroundCommands = 0
            if error == "rate_limit" {
                // No hay nada para resolver ahora: el store dice cuándo se libera y si sigue solo.
                outcome.status = .paused
            } else {
                outcome.status = .failed
                outcome.notification = stopFailureText(error)
                outcome.mayPass = passes(error)
            }
            outcome.transcript = transcript(payload, agentSessionId: agentSessionId)
        case ("grok", let name):
            return grokOutcome(name, payload: payload, status: status, agentSessionId: agentSessionId, inBackground: inBackground)
        case ("codex", _):
            if let thread = payload["thread-id"]?.string, !thread.isEmpty, thread != agentSessionId {
                // Los subagentes de Codex corren con la config del padre: sus avisos no son de esta sesión.
                if isSubagentThread(thread) { return AgentEventOutcome() }
                // Un thread nuevo en la misma sesión es un /new o /clear de Codex.
                if agentSessionId != nil { outcome.history.append((.marker, HistoryStore.newConversation)) }
                outcome.agentSessionId = thread
            }
            if payload["type"]?.string == "agent-turn-complete" {
                if let prompt = codexTurnPrompt(payload) { outcome.history.append((.user, prompt)) }
                let full = payload["last-assistant-message"]?.string
                if let full { outcome.history.append((.assistant, full)) }
                outcome.reply = summary(full)
                outcome.touchesActivity = true
                outcome.status = .waiting
                outcome.endsTurn = true
                outcome.notification = outcome.reply ?? defaultNotification
            }
        default:
            break
        }
        // Dónde trabaja el agente principal; un subagente puede correr en su propio worktree.
        if !fromSubagent, let cwd = payload["cwd"]?.string, !cwd.isEmpty { outcome.cwd = cwd }
        // Los textos vacíos no van al historial.
        outcome.history = outcome.history.compactMap { entry in
            let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : (entry.role, text)
        }
        return outcome
    }

    /// Grok Build manda hooks con los nombres de Claude, pero el payload viene en camelCase
    /// (`sessionId`, `toolName`); según la versión, también en snake_case. Se aceptan los dos.
    static func grokOutcome(_ name: String, payload: JSONValue, status: SessionStatus, agentSessionId: String?,
                            inBackground: Bool) -> AgentEventOutcome {
        func field(_ keys: String...) -> JSONValue? {
            keys.lazy.compactMap { payload[$0] }.first { $0 != .null }
        }
        func text(_ keys: String...) -> String? {
            keys.lazy.compactMap { payload[$0]?.string }.first { !$0.isEmpty }
        }
        var outcome = AgentEventOutcome()
        let fromSubagent = AgentStep.isFromSubagent(payload)
        switch name {
        case "SessionStart":
            if let id = text("sessionId", "session_id"), id != agentSessionId { outcome.agentSessionId = id }
        case "UserPromptSubmit":
            outcome.status = .working
            outcome.backgroundAgents = 0
            outcome.backgroundCommands = 0
            outcome.touchesActivity = true
            if let prompt = text("prompt", "userPrompt", "user_prompt") { outcome.history = [(.user, prompt)] }
        case "PreToolUse", "PostToolUse", "PostToolUseFailure":
            // Igual que en Claude: un subagente solo confirma que sigue trabajando.
            if !fromSubagent || status == .working { outcome.status = .working }
            if !fromSubagent {
                outcome.backgroundAgents = 0
                outcome.backgroundCommands = 0
            }
        case "Notification":
            let message = text("message", "body", "title") ?? ""
            switch notificationEffect(type: text("notification_type", "notificationType", "type") ?? "", message: message) {
            case .attention:
                guard status != .attention else { break }
                outcome.status = .attention
                outcome.notification = message.isEmpty ? permissionNotification : message
            case .idle:
                guard status == .working, !inBackground else { break }
                outcome.status = .waiting
                outcome.notification = message.isEmpty ? nil : message
            case .informative:
                break
            }
        case "Stop":
            let full = text("last_assistant_message", "lastAssistantMessage", "message")
            if let full { outcome.history = [(.assistant, full)] }
            outcome.reply = summary(full)
            outcome.touchesActivity = true
            let work = BackgroundWork.parse(field("background_tasks", "backgroundTasks"))
            outcome.backgroundAgents = work.agents
            outcome.backgroundCommands = work.others
            if work.agents > 0 {
                outcome.status = .working
            } else {
                outcome.status = .waiting
                outcome.endsTurn = true
                outcome.notification = work.total > 0 ? backgroundText(work.total) : (outcome.reply ?? defaultNotification)
            }
        case "StopFailure":
            let error = errorCode(field("error", "errorType", "error_type"))
            outcome.history = [(.marker, "\(stopFailureMarker) \(error)")]
            outcome.touchesActivity = true
            outcome.status = .failed
            outcome.backgroundAgents = 0
            outcome.backgroundCommands = 0
            outcome.notification = stopFailureText(error, provider: "xAI")
            outcome.mayPass = passes(error)
        case "StopCancelled":
            // Lo cortaste vos (Esc): te toca, sin aviso.
            outcome.status = .waiting
            outcome.backgroundAgents = 0
            outcome.backgroundCommands = 0
        default:
            break
        }
        if !fromSubagent, let cwd = text("cwd") { outcome.cwd = cwd }
        outcome.history = outcome.history.compactMap { entry in
            let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : (entry.role, text)
        }
        return outcome
    }

    /// Se guarda tal cual, en cualquier idioma: `HistoryStore.markerTitle` lo traduce al mostrarlo.
    /// Prefijo del marcador que queda en el historial cuando un turno se corta por un error.
    public static let stopFailureMarker = "⚠︎ Se cortó:"

    /// Qué pasó y qué hacer, según el `error` de StopFailure. `provider`: quién atiende al agente.
    public static func stopFailureText(_ error: String, provider: String = "Anthropic") -> String {
        switch error {
        case "rate_limit": String(localized: "Llegaste al límite de uso: reintentá cuando se libere")
        case "overloaded", "server_error": String(localized: "\(provider) está saturado: reintentá en un rato")
        case "authentication_failed": String(localized: "Tenés que volver a iniciar sesión (/login)")
        case _ where error.hasPrefix("oauth_"): String(localized: "Tenés que volver a iniciar sesión (/login)")
        case "max_output_tokens": String(localized: "La respuesta quedó a medias (límite de tokens): pedile que siga")
        case "billing_error": String(localized: "Problema de facturación: revisá el pago de tu cuenta")
        case "account_on_hold": String(localized: "Tu cuenta está suspendida: revisala en la web de \(provider)")
        case "model_not_found": String(localized: "Ese modelo no está disponible: elegí otro (/model)")
        case "cloud_credential_error": String(localized: "Tus credenciales de la nube no sirven: renovalas y reintentá")
        default: String(localized: "Un error frenó el turno: fijate qué dice la terminal y reintentá")
        }
    }

    /// Un servicio saturado, una respuesta que quedó larga o algo que no se conoce (la red). No una cuenta para revisar.
    static func passes(_ error: String) -> Bool {
        ["overloaded", "server_error", "max_output_tokens", "unknown"].contains(error)
    }

    /// Por qué se cortó, para seguir a «Se cortó:» en el historial («llegaste al límite de uso»).
    /// Los mismos códigos que `stopFailureText`; nil si el código no se conoce.
    public static func stopFailureReason(_ error: String) -> String? {
        switch error {
        case "rate_limit": String(localized: "llegaste al límite de uso")
        case "overloaded", "server_error": String(localized: "el servicio está saturado")
        case "authentication_failed": String(localized: "hay que volver a iniciar sesión (/login)")
        case _ where error.hasPrefix("oauth_"): String(localized: "hay que volver a iniciar sesión (/login)")
        case "max_output_tokens": String(localized: "la respuesta llegó al límite de tokens")
        case "billing_error": String(localized: "hubo un problema de facturación")
        case "account_on_hold": String(localized: "la cuenta está suspendida")
        case "model_not_found": String(localized: "ese modelo no está disponible")
        case "cloud_credential_error": String(localized: "las credenciales de la nube no sirven")
        default: nil
        }
    }

    /// El `error` puede venir como texto o, en otras versiones, como objeto con `type`.
    static func errorCode(_ value: JSONValue?) -> String {
        let code = value?.string ?? value?["type"]?.string ?? value?["code"]?.string ?? ""
        return code.isEmpty ? "unknown" : code
    }

    /// Cuántas tareas siguen en segundo plano según `background_tasks` (lista, número u objeto).
    static func backgroundTaskCount(_ value: JSONValue?) -> Int {
        BackgroundWork.parse(value).total
    }

    static func backgroundText(_ count: Int) -> String {
        count == 1 ? String(localized: "Terminó; queda 1 tarea en segundo plano") : String(localized: "Terminó; quedan \(count) tareas en segundo plano")
    }

    static func transcript(_ payload: JSONValue, agentSessionId: String?) -> (conversationId: String, path: String)? {
        guard let path = payload["transcript_path"]?.string, !path.isEmpty,
              let id = payload["session_id"]?.string ?? agentSessionId, !id.isEmpty else { return nil }
        return (id, path)
    }

    /// Cuerpo del aviso de PermissionRequest en español: «Pide permiso para Bash: npm test».
    public static func permissionText(toolName: String?, input: JSONValue?, cwd: String? = nil) -> String {
        switch toolName {
        // Estos dos también pasan por el diálogo de permiso, pero no piden permiso para hacer algo.
        case "ExitPlanMode":
            return String(localized: "Tiene un plan listo para que lo apruebes")
        case "AskUserQuestion":
            let question = input?["questions"]?.array?.first?["question"]?.string
            return question.flatMap { summary($0, limit: 120) }.map { String(localized: "Te hace una pregunta: \($0)") } ?? String(localized: "Te hace una pregunta")
        default:
            guard let action = ToolAction(tool: toolName, input: input, cwd: cwd) else { return permissionNotification }
            return String(localized: "Pide permiso para \(action.request)")
        }
    }

    /// Una ruta dentro de la carpeta de la sesión se muestra relativa (app/Models/User.php).
    static func relative(_ path: String, to cwd: String?) -> String {
        guard let cwd, !cwd.isEmpty else { return path }
        let base = cwd.hasSuffix("/") ? cwd : cwd + "/"
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
    }

    /// Qué hace un Notification de Claude según su `notification_type`.
    enum NotificationEffect: Equatable {
        /// Necesita que hagas algo (permiso, pregunta de un MCP, un subagente que espera).
        case attention
        /// Terminó y espera tu respuesta: solo cuenta si estaba trabajando.
        case idle
        /// Avisos del sistema que no cambian el estado (un subagente terminó, uso de la compu, cuota…).
        case informative
    }

    static let attentionTypes: Set<String> = [
        "permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "worker_permission_prompt", "agent_needs_input",
    ]
    static let informativeTypes: Set<String> = [
        "agent_completed", "push_notification", "model_refusal_fallback", "plugin_notification",
    ]
    static let informativePrefixes = ["computer_use_", "quota_", "auth_"]

    static func notificationEffect(type: String, message: String) -> NotificationEffect {
        if attentionTypes.contains(type) { return .attention }
        if type == "idle_prompt" { return .idle }
        if informativeTypes.contains(type) || informativePrefixes.contains(where: { type.hasPrefix($0) }) { return .informative }
        // Tipo desconocido (o versiones viejas sin tipo): la palabra «permission» es el respaldo.
        if message.localizedCaseInsensitiveContains("permission") { return .attention }
        return type.isEmpty ? .idle : .informative
    }

    /// El pedido que abrió un turno de Codex. `input-messages` trae todos los pedidos que siguen en su
    /// contexto (tras compactarlo, también los de turnos anteriores), en orden: el del turno es el último.
    /// Si en un turno entraron varios, la copia del rollout los tiene a todos.
    static func codexTurnPrompt(_ payload: JSONValue) -> String? {
        (payload["input-messages"]?.stringArray ?? []).last {
            let text = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !text.isEmpty && !TranscriptReader.isCodexInjected(text)
        }
    }

    /// Una línea de hasta 200 caracteres para avisos y tarjetas.
    public static func summary(_ text: String?) -> String? {
        summary(text, limit: 200)
    }

    static func summary(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !flat.isEmpty else { return nil }
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }
}

/// Regla de respaldo para cuando no llegan eventos: un agente "trabajando" que deja de producir
/// salida ya no está trabajando (terminó, lo interrumpiste o espera algo). Claude y Codex
/// animan su spinner mientras trabajan, así que el silencio es una señal confiable.
public enum SilenceRule {
    public static let silence: TimeInterval = 6
    public static let sustained: TimeInterval = 4

    public struct Verdict: Equatable, Sendable {
        public let stopWorking: Bool
        public let notify: Bool
    }

    public static func evaluate(now: Date, workingSince: Date?, lastOutput: Date, hooksSeen: Bool) -> Verdict {
        let since = workingSince ?? now
        guard now.timeIntervalSince(max(lastOutput, since)) > silence else { return Verdict(stopWorking: false, notify: false) }
        // Solo avisamos si de verdad estuvo trabajando un rato y el agente no tiene eventos propios.
        let wasBusy = lastOutput.timeIntervalSince(since) > sustained
        return Verdict(stopWorking: true, notify: wasBusy && !hooksSeen)
    }
}

extension JSONValue {
    /// Booleano de un payload (algunos agentes mandan "true" como texto).
    var asBool: Bool? {
        switch self {
        case .bool(let b): b
        case .string(let s): s == "true" ? true : (s == "false" ? false : nil)
        case .number(let n): n != 0
        default: nil
        }
    }

    /// Número de un payload (también si viene como texto).
    var asDouble: Double? {
        switch self {
        case .number(let n): n
        case .string(let s): Double(s)
        default: nil
        }
    }
}
