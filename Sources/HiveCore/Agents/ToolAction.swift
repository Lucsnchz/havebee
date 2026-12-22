import Foundation

/// Lo que un agente hace con una herramienta, en las dos formas en que se cuenta: «editar app/Order.php»
/// cuando pide permiso y «Editando Order.php» mientras lo hace.
public struct ToolAction: Equatable, Sendable {
    /// Para seguir a «Pide permiso para».
    public let request: String
    /// nil si no dice nada del trabajo (su lista de pendientes): queda a la vista lo anterior.
    public let doing: String?

    /// nil sin el nombre de la herramienta. Los de Grok (`run_terminal_command`) valen como los de Claude.
    public init?(tool: String?, input: JSONValue?, cwd: String? = nil) {
        guard let tool, !tool.isEmpty else { return nil }
        func text(_ keys: String..., limit: Int = 60) -> String? {
            keys.lazy.compactMap { AgentEventInterpreter.summary(input?[$0]?.string.map(AgentSignal.clean), limit: limit) }.first
        }
        func file(_ keys: String...) -> String? {
            keys.lazy.compactMap { input?[$0]?.string }.first { !$0.isEmpty }
        }
        /// Entera para decidir si das permiso; solo el nombre mientras trabaja.
        func name(_ path: String?) -> String? {
            path.map { AgentSignal.clean(($0 as NSString).lastPathComponent).middleTruncated(max: 48) }
        }
        var request: String?
        var doing: String?
        switch tool {
        case "Bash", "Shell", "run_terminal_command", "run_terminal_cmd":
            request = text("command", limit: 120).map { "Bash: \($0)" }
            doing = "Corriendo " + (input?["command"]?.string.flatMap(Self.shortCommand) ?? "un comando")
        case "Edit", "MultiEdit", "Write", "NotebookEdit", "search_replace", "write":
            let path = file("file_path", "notebook_path", "path", "target_notebook")
            request = path.map { "editar \(AgentEventInterpreter.relative($0, to: cwd))" }
            doing = "Editando " + (name(path) ?? "un archivo")
        case "Read", "read_file":
            let path = file("file_path", "target_file", "path")
            request = path.map { "leer \(AgentEventInterpreter.relative($0, to: cwd))" }
            doing = "Leyendo " + (name(path) ?? "un archivo")
        case "LS", "list_dir":
            doing = "Mirando " + (name(file("path", "target_directory")) ?? "la carpeta")
        case "Grep", "grep":
            doing = "Buscando " + (text("pattern").map { "«\($0)»" } ?? "en el código")
        case "Glob":
            doing = "Buscando archivos" + (text("pattern").map { " «\($0)»" } ?? "")
        case "WebFetch", "web_fetch":
            let url = text("url", limit: 2000)
            request = url.map { "abrir \($0)" }
            doing = "Leyendo " + (url.flatMap { URL(string: $0)?.host() } ?? "una página web")
        case "WebSearch", "web_search":
            let query = text("query", limit: 2000)
            request = query.map { "buscar en la web «\($0)»" }
            doing = "Buscando en la web" + (text("query").map { " «\($0)»" } ?? "")
        case "Task", "Agent", "spawn_subagent":
            request = "lanzar un subagente" + (text("description", limit: 2000).map { ": \($0)" } ?? "")
            doing = "Con un subagente" + (text("description").map { ": \($0)" } ?? "")
        case "Skill":
            doing = "Usando el skill" + (text("skill", "command").map { " \($0)" } ?? "")
        case "TaskOutput", "BashOutput", "task_output":
            doing = "Esperando una tarea en segundo plano"
        case "TaskStop", "KillShell", "kill_task":
            doing = "Cortando una tarea en segundo plano"
        case "AskUserQuestion", "ask_user_question":
            doing = "Preguntándote algo"
        case "ExitPlanMode", "exit_plan_mode":
            doing = "Mostrándote su plan"
        // Cosas suyas: su lista de pendientes, buscar qué herramientas tiene.
        case "TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet", "ToolSearch", "todo_write", "search_tool":
            break
        default:
            // MCP: mcp__<servidor>__<herramienta> en Claude, <servidor>__<herramienta> en Grok.
            let pieces = (tool.hasPrefix("mcp__") ? String(tool.dropFirst(5)) : tool).components(separatedBy: "__")
            if pieces.count >= 2 {
                let named = "\(pieces.dropFirst().joined(separator: "__")) (MCP \(pieces[0]))"
                request = "usar \(named)"
                doing = "Usando \(named)"
            } else {
                request = tool.hasPrefix("mcp__") ? "usar \(tool)" : nil
                doing = "Usando \(tool)"
            }
        }
        self.request = request ?? tool
        self.doing = doing
    }

    /// Un comando en una línea corta. Casi todos arrancan con el `cd` a la carpeta de la sesión, que no
    /// dice nada y se come el lugar.
    static func shortCommand(_ command: String) -> String? {
        var command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if command.hasPrefix("cd "), let end = command.range(of: #"\s*(&&|;|\n)\s*"#, options: .regularExpression), end.upperBound < command.endIndex {
            command = String(command[end.upperBound...])
        }
        return AgentEventInterpreter.summary(AgentSignal.clean(command), limit: 80)
    }
}
