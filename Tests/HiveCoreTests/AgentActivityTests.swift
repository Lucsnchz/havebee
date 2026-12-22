import Foundation
import Testing
@testable import HiveCore

@Suite("Qué está haciendo el agente")
struct AgentActivityTests {
    private func doing(_ tool: String, _ input: JSONValue? = nil) -> String? { ToolAction(tool: tool, input: input)?.doing }

    @Test("Cada herramienta, en palabras; las de Grok dicen lo mismo que las de Claude", arguments: [
        ("Bash", ["command": "php artisan test"] as JSONValue, "Corriendo php artisan test"),
        ("run_terminal_command", ["command": "npm test"] as JSONValue, "Corriendo npm test"),
        ("Bash", [:] as JSONValue, "Corriendo un comando"),
        ("Edit", ["file_path": "/code/tienda/app/Models/Order.php"] as JSONValue, "Editando Order.php"),
        ("Write", ["file_path": "/code/tienda/notas.md"] as JSONValue, "Editando notas.md"),
        ("search_replace", ["file_path": "/code/tienda/app.php"] as JSONValue, "Editando app.php"),
        ("NotebookEdit", ["notebook_path": "/code/datos.ipynb"] as JSONValue, "Editando datos.ipynb"),
        ("Edit", [:] as JSONValue, "Editando un archivo"),
        ("Read", ["file_path": "/code/tienda/routes/web.php"] as JSONValue, "Leyendo web.php"),
        ("read_file", ["target_file": "routes/web.php"] as JSONValue, "Leyendo web.php"),
        ("list_dir", ["target_directory": "/code/tienda/app/"] as JSONValue, "Mirando app"),
        ("Grep", ["pattern": "stock"] as JSONValue, "Buscando «stock»"),
        ("Grep", [:] as JSONValue, "Buscando en el código"),
        ("Glob", ["pattern": "**/*.php"] as JSONValue, "Buscando archivos «**/*.php»"),
        ("WebFetch", ["url": "https://laravel.com/docs/13.x/queues?x=1"] as JSONValue, "Leyendo laravel.com"),
        ("WebFetch", ["url": "no es una dirección"] as JSONValue, "Leyendo una página web"),
        ("WebSearch", ["query": "laravel 13"] as JSONValue, "Buscando en la web «laravel 13»"),
        ("Task", ["description": "Revisar el checkout"] as JSONValue, "Con un subagente: Revisar el checkout"),
        ("spawn_subagent", [:] as JSONValue, "Con un subagente"),
        ("Skill", ["skill": "commit"] as JSONValue, "Usando el skill commit"),
        ("TaskOutput", ["task_id": "b1"] as JSONValue, "Esperando una tarea en segundo plano"),
        ("mcp__laravel-boost__search-docs", [:] as JSONValue, "Usando search-docs (MCP laravel-boost)"),
        ("github__create_issue", [:] as JSONValue, "Usando create_issue (MCP github)"),
        ("Artifact", [:] as JSONValue, "Usando Artifact"),
    ])
    func phrases(tool: String, input: JSONValue, text: String) {
        #expect(doing(tool, input) == text)
    }

    @Test("Los comandos y los nombres largos se acortan, en una sola línea y sin el cd del principio")
    func shortened() throws {
        let long = "php artisan migrate --force && " + String(repeating: "echo hola && ", count: 30) + "\n  echo fin"
        let command = try #require(doing("Bash", ["command": .string(long)]))
        #expect(command.hasPrefix("Corriendo php artisan migrate --force && echo hola") && command.hasSuffix("…"))
        #expect(command.count <= 95)
        for text in ["cd /Users/yo/code/tienda && php artisan test", "cd \"/code/mi tienda\"; php artisan test", "  cd app\nphp artisan test\n"] {
            #expect(doing("Bash", ["command": .string(text)]) == "Corriendo php artisan test", "\(text)")
        }
        #expect(doing("Bash", ["command": "cd app"]) == "Corriendo cd app")
        let file = "2026_10_02_000000_" + String(repeating: "create_orders_", count: 8) + "table.php"
        let edit = try #require(doing("Edit", ["file_path": .string("/code/" + file)]))
        #expect(edit.count <= 60 && edit.hasPrefix("Editando 2026_10_02") && edit.hasSuffix("table.php"))
        // Lo escribe el modelo: sin caracteres que cambien cómo se lee.
        #expect(doing("Bash", ["command": "echo \u{202E}abc\u{7}"]) == "Corriendo echo abc")
    }

    @Test("Sus tareas internas no tapan lo que se venía viendo", arguments: ["TodoWrite", "TaskUpdate", "ToolSearch", "todo_write"])
    func internalTools(tool: String) {
        #expect(doing(tool) == nil)
        #expect(AgentStep(event("PreToolUse", ["tool_name": .string(tool)])) == nil)
    }

    // MARK: - Los pasos

    private let start = Date(timeIntervalSince1970: 1_790_942_400)

    private func event(_ name: String, _ payload: JSONValue, source: String = "claude") -> HiveEvent {
        HiveEvent(sessionId: UUID(), source: source, name: name, payload: payload)
    }

    /// Lo que se ve después de cada evento, uno por segundo.
    private func shown(_ events: [HiveEvent]) -> [String?] {
        var activity = AgentActivity()
        return events.enumerated().map { second, event in
            let now = start.addingTimeInterval(Double(second))
            if let step = AgentStep(event) { activity.apply(step, at: now) }
            return activity.text(at: now)
        }
    }

    private func tool(_ name: String, _ id: String, _ tool: String, _ input: JSONValue = [:]) -> HiveEvent {
        event(name, ["tool_name": .string(tool), "tool_use_id": .string(id), "tool_input": input])
    }

    @Test("Tu pedido hasta la primera herramienta; después, la que corre")
    func turn() {
        #expect(shown([event("UserPromptSubmit", ["prompt": "Agregá validación\nde stock"]),
                       tool("PreToolUse", "1", "Read", ["file_path": "/c/web.php"]),
                       tool("PostToolUse", "1", "Read"),
                       tool("PreToolUse", "2", "Edit", ["file_path": "/c/Order.php"]),
                       event("UserPromptSubmit", ["prompt": "Terminó una tarea", "source": "system"]),
                       event("UserPromptSubmit", ["prompt": .string(InterruptedWork.prompt)])])
            == ["Tu pedido: Agregá validación de stock", "Leyendo web.php", "Leyendo web.php", "Editando Order.php",
                AgentActivity.thinking, "Retomando lo que quedó a medias"])
        #expect(AgentActivity().text(at: start) == nil)
    }

    @Test("Una herramienta que terminó hace rato no se ve como si siguiera corriendo")
    func finishedTool() {
        var activity = AgentActivity()
        activity.apply(.started(id: "1", text: "Corriendo php artisan test"), at: start)
        #expect(activity.text(at: start.addingTimeInterval(600)) == "Corriendo php artisan test")
        activity.apply(.finished(id: "1"), at: start.addingTimeInterval(600))
        #expect(activity.text(at: start.addingTimeInterval(601)) == "Corriendo php artisan test")
        #expect(activity.text(at: start.addingTimeInterval(600 + AgentActivity.linger)) == AgentActivity.thinking)
    }

    @Test("En paralelo: si termina la última, se ve la que sigue corriendo; una rechazada no queda colgada")
    func parallel() {
        #expect(shown([tool("PreToolUse", "1", "Bash", ["command": "npm test"]),
                       tool("PreToolUse", "2", "Read", ["file_path": "/c/a.php"]),
                       tool("PostToolUse", "2", "Read")])
            == ["Corriendo npm test", "Leyendo a.php", "Corriendo npm test"])
        // «rm» se rechazó: no llega su PostToolUse, solo el fin de la tanda.
        #expect(shown([tool("PreToolUse", "1", "Bash", ["command": "rm -rf build"]), event("PostToolBatch", ["tool_calls": []]),
                       tool("PreToolUse", "2", "Read", ["file_path": "/c/a.php"]), tool("PostToolUseFailure", "2", "Read"),
                       event("PostToolBatch", ["tool_calls": []]), event("Stop", [:]), event("Stop", [:])])
            == ["Corriendo rm -rf build", "Corriendo rm -rf build", "Leyendo a.php", "Leyendo a.php", "Leyendo a.php", "Leyendo a.php",
                AgentActivity.thinking])
    }

    @Test("Los pasos de un subagente no pisan los del agente principal", arguments: [
        ("claude", "agent_id"), ("grok", "agentId"), ("grok", "subagentType"),
    ])
    func subagents(source: String, key: String) {
        let main = event("PreToolUse", ["tool_name": "Task", "tool_use_id": "1", "tool_input": ["description": "Revisar el checkout"]], source: source)
        let inside = ["PreToolUse", "PostToolUse", "PostToolBatch", "UserPromptSubmit"].map {
            event($0, .object(["tool_name": "Read", "tool_use_id": "9", "tool_input": ["file_path": "/c/a.php"], "prompt": "x", key: "sub-1"]), source: source)
        }
        #expect(shown([main] + inside) == Array(repeating: "Con un subagente: Revisar el checkout", count: 5))
    }

    @Test("Grok los cuenta en camelCase; Codex y Gemini no cuentan nada")
    func otherAgents() {
        let started = event("PreToolUse", ["toolName": "run_terminal_command", "toolUseId": "t1", "toolInput": ["command": "npm test"]], source: "grok")
        #expect(AgentStep(started) == .started(id: "t1", text: "Corriendo npm test"))
        #expect(AgentStep(event("UserPromptSubmit", ["userPrompt": "Arreglá el login"], source: "grok")) == .turn("Tu pedido: Arreglá el login"))
        for source in ["codex", "gemini"] {
            #expect(AgentStep(event("PreToolUse", ["tool_name": "Bash"], source: source)) == nil)
        }
    }

    @Test("En Grok, una que los permisos no dejan correr no queda como si siguiera, ni tapa a la que corre a la vez")
    func grokDenied() {
        func grok(_ name: String, _ id: String, _ tool: String, _ input: JSONValue = [:]) -> HiveEvent {
            event(name, ["toolName": .string(tool), "toolUseId": .string(id), "toolInput": input], source: "grok")
        }
        let denied = grok("PermissionDenied", "2", "run_terminal_command")
        #expect(shown([grok("PreToolUse", "1", "run_terminal_command", ["command": "npm test"]),
                       grok("PreToolUse", "2", "run_terminal_command", ["command": "rm -rf storage"]), denied,
                       grok("PostToolUse", "1", "run_terminal_command")] + Array(repeating: event("Stop", [:], source: "grok"), count: 3))
            == ["Corriendo npm test", "Corriendo rm -rf storage", "Corriendo npm test", "Corriendo npm test", "Corriendo npm test",
                "Corriendo npm test", AgentActivity.thinking])
        // Hive se lo pide, y no cambia el estado: el turno sigue.
        #expect(EventBridge.grokEvents.contains("PermissionDenied"))
        #expect(AgentEventInterpreter.interpret(denied, status: .working, agentSessionId: "g-1").status == nil)
    }

    @Test("Un subagente de Grok no saca a la sesión de tu turno")
    func grokSubagentStatus() {
        let inside = event("PreToolUse", ["toolName": "read_file", "subagentType": "explore"], source: "grok")
        #expect(AgentEventInterpreter.interpret(inside, status: .waiting, agentSessionId: "g-1").status == nil)
        #expect(AgentEventInterpreter.interpret(inside, status: .working, agentSessionId: "g-1").status == .working)
    }
}
