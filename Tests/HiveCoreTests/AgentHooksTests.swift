import Foundation
import Testing
@testable import HiveCore

/// Hooks de Claude 2.1.x que Hive suma: StopFailure, PermissionRequest, PostToolUseFailure,
/// subagentes, tareas en segundo plano y mensajes automáticos.
@Suite("Hooks nuevos de Claude")
struct AgentHooksTests {
    func run(_ name: String, _ payload: JSONValue = [:], status: SessionStatus = .working, agentId: String? = "actual") -> AgentEventOutcome {
        AgentEventInterpreter.interpret(HiveEvent(sessionId: UUID(), source: "claude", name: name, payload: payload),
                                        status: status, agentSessionId: agentId)
    }

    @Test("StopFailure: «Se cortó», con el motivo y qué hacer en español", arguments: [
        ("overloaded", "Anthropic está saturado: reintentá en un rato"),
        ("server_error", "Anthropic está saturado: reintentá en un rato"),
        ("authentication_failed", "Tenés que volver a iniciar sesión (/login)"),
        ("oauth_org_not_allowed", "Tenés que volver a iniciar sesión (/login)"),
        ("max_output_tokens", "La respuesta quedó a medias (límite de tokens): pedile que siga"),
        ("billing_error", "Problema de facturación: revisá el pago de tu cuenta"),
        ("account_on_hold", "Tu cuenta está suspendida: revisala en la web de Anthropic"),
        ("model_not_found", "Ese modelo no está disponible: elegí otro (/model)"),
        ("cloud_credential_error", "Tus credenciales de la nube no sirven: renovalas y reintentá"),
        ("invalid_request", "Un error frenó el turno: fijate qué dice la terminal y reintentá"),
        ("unknown", "Un error frenó el turno: fijate qué dice la terminal y reintentá"),
    ])
    func stopFailure(error: String, text: String) {
        let o = run("StopFailure", ["error": .string(error), "error_details": "429"])
        #expect(o.status == .failed)
        #expect(o.notification == text)
        // No es algo que haya respondido: la tarjeta conserva la última respuesta de verdad.
        #expect(o.reply == nil)
        #expect(o.touchesActivity)
        #expect(o.history.map(\.role) == [.marker])
        #expect(o.history.first?.text == "⚠︎ Se cortó: \(error)")
    }

    @Test("Llegar al límite de uso no es un error para resolver: queda «En pausa»")
    func usageLimit() {
        let o = run("StopFailure", ["error": "rate_limit", "last_assistant_message": "You've hit your session limit · resets 3pm"])
        #expect(o.status == .paused)
        #expect(o.notification == nil && o.reply == nil) // el texto lo arma `UsagePause`, con la hora
        #expect(o.history.map(\.text) == ["⚠︎ Se cortó: rate_limit"])
    }

    @Test("StopFailure guarda la marca y el transcript, no el error como si lo hubiera dicho Claude")
    func stopFailureMessage() throws {
        let o = run("StopFailure", ["error": "server_error", "last_assistant_message": "API Error: 529 Overloaded",
                                    "session_id": "c-1", "transcript_path": "/t/c-1.jsonl"])
        #expect(o.history.map(\.role) == [.marker])
        #expect(o.history.map(\.text) == ["⚠︎ Se cortó: server_error"])
        let transcript = try #require(o.transcript)
        #expect(transcript.conversationId == "c-1" && transcript.path == "/t/c-1.jsonl")
        // Sin el campo `error` (o con otro formato) igual avisa.
        #expect(run("StopFailure").notification == AgentEventInterpreter.stopFailureText("unknown"))
        #expect(run("StopFailure", ["error": ["type": "overloaded"]]).notification == AgentEventInterpreter.stopFailureText("overloaded"))
    }

    @Test("PermissionRequest: pide permiso al instante con un texto en español", arguments: [
        (["tool_name": "Bash", "tool_input": ["command": "npm test"]] as JSONValue, "Pide permiso para Bash: npm test"),
        (["tool_name": "Edit", "cwd": "/code/x", "tool_input": ["file_path": "/code/x/app/Models/User.php"]] as JSONValue,
         "Pide permiso para editar app/Models/User.php"),
        (["tool_name": "Write", "tool_input": ["file_path": "/otro/lado.txt"]] as JSONValue, "Pide permiso para editar /otro/lado.txt"),
        (["tool_name": "WebFetch", "tool_input": ["url": "https://laravel.com"]] as JSONValue, "Pide permiso para abrir https://laravel.com"),
        (["tool_name": "mcp__laravel-boost__database-query", "tool_input": [:]] as JSONValue,
         "Pide permiso para usar database-query (MCP laravel-boost)"),
        (["tool_name": "Task"] as JSONValue, "Pide permiso para lanzar un subagente"),
        (["tool_name": "Task", "tool_input": ["description": "Revisar los modelos"]] as JSONValue,
         "Pide permiso para lanzar un subagente: Revisar los modelos"),
        (["tool_name": "Glob", "tool_input": ["pattern": "**/*.php"]] as JSONValue, "Pide permiso para Glob"),
        // El plan y las preguntas pasan por el mismo diálogo, pero no son un permiso.
        (["tool_name": "ExitPlanMode", "tool_input": ["plan": "1. Migrar"]] as JSONValue, "Tiene un plan listo para que lo apruebes"),
        (["tool_name": "AskUserQuestion", "tool_input": ["questions": [["question": "¿Uso Pest o PHPUnit?", "header": "Tests"]]]] as JSONValue,
         "Te hace una pregunta: ¿Uso Pest o PHPUnit?"),
        (["tool_name": "AskUserQuestion"] as JSONValue, "Te hace una pregunta"),
        ([:] as JSONValue, AgentEventInterpreter.permissionNotification),
    ])
    func permissionRequest(payload: JSONValue, text: String) {
        for status in [SessionStatus.working, .waiting, .idle] {
            let o = run("PermissionRequest", payload, status: status)
            #expect(o.status == .attention)
            #expect(o.notification == text)
            #expect(o.history.isEmpty && !o.touchesActivity)
        }
    }

    @Test("Un comando largo de Bash se resume en una línea")
    func longCommand() {
        let command = "php artisan migrate --force && " + String(repeating: "echo hola && ", count: 20) + "\n  echo fin"
        let text = AgentEventInterpreter.permissionText(toolName: "Bash", input: ["command": .string(command)])
        #expect(text.hasPrefix("Pide permiso para Bash: php artisan migrate --force && echo hola"))
        #expect(!text.contains("\n"))
        #expect(text.hasSuffix("…"))
    }

    @Test("PostToolUse y UserPromptSubmit sacan de «Necesita permiso»")
    func leavesAttention() {
        #expect(run("PostToolUse", ["tool_name": "Bash"], status: .attention).status == .working)
        #expect(run("UserPromptSubmit", ["prompt": "dale"], status: .attention).status == .working)
        // Después del permiso, el Notification permission_prompt de los 6 s no hace nada.
        #expect(run("Notification", ["notification_type": "permission_prompt", "message": "x"], status: .attention) == AgentEventOutcome())
    }

    @Test("PostToolUseFailure: si lo cortaste con Esc te toca; si no, sigue trabajando")
    func toolFailure() {
        #expect(run("PostToolUseFailure", ["tool_name": "Bash", "is_interrupt": true], status: .attention).status == .waiting)
        #expect(run("PostToolUseFailure", ["tool_name": "Bash", "is_interrupt": true], status: .working).notification == nil)
        #expect(run("PostToolUseFailure", ["tool_name": "Bash", "error": "exit 1"], status: .attention).status == .working)
        #expect(run("PostToolUseFailure", ["tool_name": "Bash", "is_interrupt": false], status: .waiting).status == .working)
    }

    @Test("Con agent_id (subagente) las herramientas solo confirman que sigue trabajando", arguments: [
        "PreToolUse", "PostToolUse", "PostToolUseFailure",
    ])
    func subagentTools(name: String) {
        let payload: JSONValue = ["tool_name": "Read", "agent_id": "sub-1"]
        #expect(run(name, payload, status: .working).status == .working)
        for status in [SessionStatus.waiting, .idle, .attention] {
            #expect(run(name, payload, status: status).status == nil, "\(name) en \(status)")
        }
        // Un Esc dentro de un subagente no dice nada del principal.
        #expect(run("PostToolUseFailure", ["agent_id": "sub-1", "is_interrupt": true], status: .working).status == nil)
    }

    @Test("Stop con tareas en segundo plano: te toca, pero avisa que quedan", arguments: [
        (["background_tasks": [["id": "a"], ["id": "b"]]] as JSONValue, "Terminó; quedan 2 tareas en segundo plano"),
        (["background_tasks": [["id": "a"]]] as JSONValue, "Terminó; queda 1 tarea en segundo plano"),
        (["background_tasks": .number(3)] as JSONValue, "Terminó; quedan 3 tareas en segundo plano"),
        (["background_tasks": [] as JSONValue, "last_assistant_message": "Listo"] as JSONValue, "Listo"),
    ])
    func backgroundTasks(payload: JSONValue, text: String) {
        let o = run("Stop", payload)
        #expect(o.status == .waiting)
        #expect(o.notification == text)
    }

    @Test("Un background_tasks con un número absurdo no hace caer a Hive")
    func backgroundTasksOutOfRange() {
        #expect(AgentEventInterpreter.backgroundTaskCount(.number(1e300)) == 10_000)
        #expect(AgentEventInterpreter.backgroundTaskCount(.number(-3)) == 0)
        #expect(AgentEventInterpreter.backgroundTaskCount(.number(2.9)) == 2)
        #expect(run("Stop", ["background_tasks": .number(1e300)]).status == .waiting)
    }

    @Test("Un prompt automático (source ≠ user) trabaja pero no cuenta como tuyo", arguments: [
        "system", "loop_wakeup", "schedule_wakeup", "poll_event", "sdk",
    ])
    func automaticPrompt(source: String) {
        let o = run("UserPromptSubmit", ["prompt": "<task-notification>Terminó el build</task-notification>", "source": .string(source)],
                    status: .waiting)
        #expect(o.status == .working)
        #expect(o.history.map(\.role) == [.system])
        #expect(!o.touchesActivity)
        let mine = run("UserPromptSubmit", ["prompt": "Hacé el login", "source": "user"], status: .waiting)
        #expect(mine.history.map(\.role) == [.user] && mine.touchesActivity)
    }

    @Test("SessionStart y Stop informan el transcript de la conversación")
    func transcript() throws {
        let start = run("SessionStart", ["session_id": "nuevo", "source": "startup", "transcript_path": "/c/nuevo.jsonl"])
        #expect(start.transcript?.conversationId == "nuevo")
        #expect(start.transcript?.path == "/c/nuevo.jsonl")
        // Sin session_id en el payload, usa la conversación actual.
        let stop = run("Stop", ["transcript_path": "/c/actual.jsonl"])
        #expect(stop.transcript?.conversationId == "actual")
        #expect(run("Stop", [:]).transcript == nil)
        #expect(run("SessionStart", ["session_id": "x", "transcript_path": ""]).transcript == nil)
    }

    @Test("Los hooks nuevos quedan registrados en los ajustes de Claude")
    func registered() throws {
        let hooks = try #require(EventBridge.claudeSettings["hooks"]?.object)
        for name in ["StopFailure", "PermissionRequest", "PostToolUse", "PostToolUseFailure"] {
            #expect(hooks[name] != nil, "falta \(name)")
        }
        #expect(hooks["PermissionRequest"]?.array?.first?["matcher"]?.string == "*")
        #expect(hooks["PostToolUse"]?.array?.first?["matcher"]?.string == "*")
        #expect(hooks["StopFailure"]?.array?.first?["hooks"]?.array?.first?["command"]?.string == #""${HIVE_EVENT_BIN:-true}" claude StopFailure"#)
        // La tanda no es de una herramienta: va sin matcher.
        #expect(hooks["PostToolBatch"]?.array?.first?["matcher"] == nil)
        #expect(hooks["PostToolBatch"]?.array?.first?["hooks"]?.array?.first?["command"]?.string == #""${HIVE_EVENT_BIN:-true}" claude PostToolBatch"#)
    }

    /// Payloads como los que mandó Claude Code 2.1.327 en una corrida real (18/11/2026): un `rm` sin
    /// aprobar en paralelo con un `echo`, y lo mismo dentro de un subagente.
    static let rm: JSONValue = ["command": "rm -f ./nada.txt", "description": "Force-remove nada.txt if it exists"]
    static let echo: JSONValue = ["command": "echo hola", "description": "Print hola"]
    static func batchPayload(agentId: String? = nil, _ inputs: [JSONValue]) -> JSONValue {
        var payload: [String: JSONValue] = [
            "hook_event_name": "PostToolBatch",
            "tool_calls": .array(inputs.enumerated().map { i, input -> JSONValue in
                ["tool_name": "Bash", "tool_input": input, "tool_use_id": .string("toolu_\(i)"), "tool_response": "…"]
            }),
        ]
        if let agentId { payload["agent_id"] = .string(agentId) }
        return .object(payload)
    }

    func batch(_ payload: JSONValue, pending: PermissionRequestKey?, status: SessionStatus = .attention) -> AgentEventOutcome {
        AgentEventInterpreter.interpret(HiveEvent(sessionId: UUID(), source: "claude", name: "PostToolBatch", payload: payload),
                                        status: status, agentSessionId: "actual", pendingPermission: pending)
    }

    @Test("PostToolBatch: el permiso que se venció o se rechazó solo deja de esperarte")
    func settledPermission() throws {
        let asked = run("PermissionRequest", ["tool_name": "Bash", "tool_input": Self.rm])
        let pending = try #require(asked.permissionRequest)
        #expect(pending.agentId == nil)

        // La tanda trae el pedido: ya no te espera, trabaja.
        let settled = batch(Self.batchPayload([Self.echo, Self.rm]), pending: pending)
        #expect(settled.status == .working)
        #expect(settled.permissionSettled)
        #expect(settled.notification == nil)
        // Una tanda sin el pedido no lo resuelve.
        #expect(batch(Self.batchPayload([Self.echo]), pending: pending).status == nil)
        // Lo aprobaste con Enter: ya trabaja y no hay nada que cambiar.
        #expect(batch(Self.batchPayload([Self.echo, Self.rm]), pending: nil, status: .working) == AgentEventOutcome())
        // «Necesita permiso» sin pedido anotado (un subagente en segundo plano que espera, por ejemplo): sigue igual.
        #expect(batch(Self.batchPayload([Self.echo, Self.rm]), pending: nil).status == nil)
    }

    @Test("Un pedido deja de esperar cuando corre su herramienta o se resuelve su tanda, no con la de otro agente")
    func settledByEvent() {
        let asked = PermissionRequestKey(toolName: "Bash", input: Self.rm, agentId: "a1")
        func isSettled(_ name: String, _ payload: JSONValue) -> Bool {
            asked.isSettled(by: HiveEvent(sessionId: UUID(), source: "claude", name: name, payload: payload))
        }
        for name in ["PostToolUse", "PostToolUseFailure"] {
            #expect(isSettled(name, ["tool_name": "Bash", "tool_input": Self.rm, "agent_id": "a1"]))
            #expect(!isSettled(name, ["tool_name": "Bash", "tool_input": Self.rm]))
            #expect(!isSettled(name, ["tool_name": "Bash", "tool_input": Self.echo, "agent_id": "a1"]))
        }
        #expect(!isSettled("PreToolUse", ["tool_name": "Bash", "tool_input": Self.rm, "agent_id": "a1"]))
        #expect(isSettled("PostToolBatch", Self.batchPayload(agentId: "a1", [Self.echo, Self.rm])))
        #expect(!isSettled("PostToolBatch", Self.batchPayload([Self.echo, Self.rm])))
    }

    @Test("PostToolBatch: el pedido de un subagente se resuelve solo con la tanda de ese subagente")
    func settledBySameAgent() throws {
        let asked = run("PermissionRequest", ["tool_name": "Bash", "tool_input": Self.rm, "agent_id": "a573f0ec49373f183"])
        let pending = try #require(asked.permissionRequest)
        #expect(pending.agentId == "a573f0ec49373f183")

        #expect(batch(Self.batchPayload([Self.rm]), pending: pending).status == nil)
        #expect(batch(Self.batchPayload(agentId: "otro", [Self.rm]), pending: pending).status == nil)
        #expect(batch(Self.batchPayload(agentId: "a573f0ec49373f183", [Self.rm]), pending: pending).status == .working)
        // Y al revés: la tanda de un subagente no resuelve el pedido del principal.
        let main = PermissionRequestKey(toolName: "Bash", input: Self.rm)
        #expect(batch(Self.batchPayload(agentId: "a573f0ec49373f183", [Self.rm]), pending: main).status == nil)
    }
}
