import Foundation
import Testing
@testable import HiveCore

@Suite("Sesión nueva con un pedido y opciones")
struct SessionStartTests {
    func plan(_ kind: SessionKind, _ start: SessionStart?, agentId: String? = nil, exists: Bool = false,
              configure: (inout LaunchContext) -> Void = { _ in }) -> LaunchPlan {
        var ctx = LaunchContext(session: Session(name: "Chat", kind: kind, agentSessionId: agentId, start: start),
                                project: Project(name: "P", path: "/repo"), branch: Branch(name: "main", mode: .main),
                                directory: "/repo", path: "/bin", inheritedEnvironment: [:],
                                paths: HivePaths(root: URL(fileURLWithPath: "/Hive")), historyHint: false, newAgentId: "nuevo",
                                claudeConversationExists: exists, grokConversationExists: exists)
        configure(&ctx)
        return LaunchPlanner.plan(ctx)
    }

    @Test("El pedido va entero y al final, después de --, con comillas, renglones y un guion adelante", arguments: [SessionKind.claude, .codex, .grok])
    func promptArgument(kind: SessionKind) {
        let prompt = "--borrá 'esto' y \"aquello\"\n\n- $HOME `ls` \\ fin 🐝"
        let plan = plan(kind, SessionStart(prompt: prompt)) { $0.mcpFile = URL(fileURLWithPath: "/Hive/mcp/scoped.json") }
        #expect(Array(plan.args.suffix(2)) == ["--", prompt])
        #expect(plan.args.filter { $0 == prompt }.count == 1)
        #expect(plan.sendsPrompt && !plan.continuesInterruptedWork)
        // Sin pedido, los argumentos de siempre.
        #expect(!self.plan(kind, nil).args.contains("--") && !self.plan(kind, nil).sendsPrompt)
    }

    @Test("Una sola palabra igual a un subcomando es un pedido")
    func singleWord() {
        // Claude busca subcomandos también después del `--`: el espacio lo evita.
        #expect(Array(plan(.claude, SessionStart(prompt: "doctor")).args.suffix(2)) == ["--", "doctor "])
        #expect(Array(plan(.codex, SessionStart(prompt: "review")).args.suffix(2)) == ["--", "review"])
        #expect(Array(plan(.grok, SessionStart(prompt: "update")).args.suffix(2)) == ["--", "update"])
        #expect(plan(.claude, SessionStart(prompt: "doctor\ncasa")).args.last == "doctor\ncasa")
    }

    @Test("Un pedido que ya salió no se vuelve a mandar, ni se mezcla con retomar lo interrumpido")
    func onlyOnce() {
        for kind in [SessionKind.claude, .codex, .grok] {
            var sent = SessionStart(prompt: "Arreglá el login")
            sent.promptSent = true
            let relaunched = plan(kind, sent)
            #expect(!relaunched.sendsPrompt && !relaunched.args.contains("Arreglá el login"))
            let resumed = plan(kind, SessionStart(prompt: "Arreglá el login"), agentId: "a", exists: true) { $0.resumeInterruptedWork = true }
            #expect(resumed.continuesInterruptedWork && !resumed.sendsPrompt)
            #expect(resumed.args.last == InterruptedWork.prompt && !resumed.args.contains("Arreglá el login"))
        }
    }

    @Test("Las opciones, con el argumento de cada agente")
    func options() {
        func options(_ kind: SessionKind, _ permissions: AgentPermissions?) -> [String] {
            SessionStart(model: "m", effort: "high", permissions: permissions).options(for: kind)
        }
        #expect(options(.claude, .ask) == ["--model", "m", "--effort", "high", "--permission-mode", "manual"])
        #expect(options(.claude, .edits).suffix(2) == ["--permission-mode", "acceptEdits"])
        #expect(options(.claude, .auto).suffix(2) == ["--permission-mode", "auto"])
        #expect(options(.claude, .readOnly).suffix(2) == ["--permission-mode", "plan"])
        #expect(options(.codex, .readOnly) == ["--model", "m", "-c", #"model_reasoning_effort="high""#, "--sandbox", "read-only"])
        #expect(options(.codex, .edits).suffix(4) == ["--sandbox", "workspace-write", "--ask-for-approval", "on-request"])
        #expect(options(.codex, .auto).last == "--approve-for-me")
        #expect(options(.grok, .ask) == ["--model", "m", "--reasoning-effort", "high", "--permission-mode", "default"])
        #expect(options(.grok, .readOnly).last == "plan")
        #expect(options(.gemini, .readOnly).isEmpty && options(.shell, .auto).isEmpty)
        #expect(SessionStart().options(for: .claude).isEmpty)
    }

    @Test("Ningún permiso saltea todas las preguntas, y Codex no ofrece el que no tiene")
    func offeredPermissions() {
        for kind in SessionKind.allCases {
            #expect(AgentPermissions.offered(by: kind).isEmpty == !kind.takesPrompt)
            for permission in AgentPermissions.offered(by: kind) {
                let args = SessionStart(permissions: permission).options(for: kind).joined(separator: " ")
                #expect(!args.contains("bypass") && !args.contains("dangerously") && !args.contains("danger-full-access")
                        && !args.contains("never") && !args.contains("dontAsk"))
                #expect(!permission.label(for: kind).isEmpty && !permission.explanation(for: kind).isEmpty)
            }
        }
        #expect(!AgentPermissions.offered(by: .codex).contains(.ask))
    }

    @Test("Las opciones van al empezar la conversación; al retomarla cada agente vuelve con las suyas", arguments: [SessionKind.claude, .codex, .grok])
    func optionsOnlyAtStart(kind: SessionKind) throws {
        let start = SessionStart(model: "m", effort: "high", permissions: .readOnly)
        let fresh = plan(kind, start)
        let index = try #require(fresh.args.firstIndex(of: "--model"))
        #expect(fresh.args[index + 1] == "m")
        let resumed = plan(kind, start, agentId: "a", exists: true).args
        #expect(!resumed.contains("--model") && !resumed.contains("--permission-mode") && !resumed.contains("--sandbox"))
        // El esfuerzo se le repite solo a Claude, que no lo guarda con la conversación.
        #expect(resumed.contains("--effort") == (kind == .claude) && !resumed.contains { $0.contains("reasoning") })
        if kind != .codex {
            // Se cerró antes de guardar la conversación: empieza de cero, con lo que elegiste.
            #expect(plan(kind, start, agentId: "a").args.contains("--model"))
        }
    }

    @Test("«Preguntar antes de cada cambio» se repite al retomar en Claude: si no, vuelve con el defaultMode de sus ajustes")
    func asksAfterResuming() throws {
        let args = plan(.claude, SessionStart(effort: "high", permissions: .ask), agentId: "a", exists: true).args
        let index = try #require(args.firstIndex(of: "--permission-mode"))
        #expect(args.prefix(2) == ["--resume", "a"] && args[index + 1] == "manual" && args.contains("--effort"))
        // También cuando retoma solo un trabajo cortado.
        let continued = plan(.claude, SessionStart(permissions: .ask), agentId: "a", exists: true) { $0.resumeInterruptedWork = true }
        #expect(continued.continuesInterruptedWork && continued.args.contains("manual"))
        for permissions in [AgentPermissions.edits, .auto, .readOnly] {
            #expect(SessionStart(permissions: permissions).resumeOptions(for: .claude).isEmpty)
        }
        #expect(SessionStart(permissions: .ask).resumeOptions(for: .grok).isEmpty)
    }

    @Test("La que revisa sola no puede pedir que le abran la puerta, ni a vos ni a quien tengas configurado")
    func reviewerNeverAsks() {
        var start = SessionStart(prompt: "Revisá", permissions: .readOnly, secondOpinionOf: UUID())
        for isReview in [nil, true] as [Bool?] {
            start.isReview = isReview
            for resuming in [false, true] {
                let args = plan(.codex, start, agentId: resuming ? "a" : nil, exists: resuming).args
                #expect(args.contains("read-only") && args.contains("never") == (isReview == true))
                #expect(!plan(.claude, start, agentId: "a", exists: resuming).args.contains("never"))
            }
        }
    }

    @Test("Una segunda opinión vuelve en solo lectura con cualquiera, digan lo que digan los permisos guardados",
          arguments: [(SessionKind.claude, ["--permission-mode", "plan"]), (.codex, ["--sandbox", "read-only"]), (.grok, ["--permission-mode", "plan"])])
    func opinionResumes(kind: SessionKind, restriction: [String]) {
        for permissions in [AgentPermissions?.none, .auto, .edits, .readOnly] {
            let start = SessionStart(permissions: permissions, secondOpinionOf: UUID())
            for resuming in [false, true] {
                let args = plan(kind, start, agentId: kind == .codex && !resuming ? nil : "a", exists: resuming).args
                #expect(args.contains { $0 == "--resume" || $0 == "resume" } == resuming)
                #expect(args.indices.contains { args[$0...].starts(with: restriction) })
                #expect(!args.contains("--approve-for-me") && !args.contains("acceptEdits") && !args.contains("workspace-write"))
            }
        }
    }

    @Test("Lo que dice cada permiso no promete de más: qué borra «Editar sin preguntar» y qué puede hacer Claude al planificar")
    func explanations() throws {
        func text(_ kind: SessionKind, _ permissions: AgentPermissions, opinion: Bool = false) throws -> String {
            try #require(SessionStart(permissions: permissions, secondOpinionOf: opinion ? UUID() : nil).explanation(for: kind))
        }
        #expect(try text(.claude, .edits) == "Cambia, mueve y borra archivos de la carpeta sin pedirte permiso. Para otros comandos te pregunta.")
        #expect(try text(.claude, .readOnly) == "Lee el proyecto y te muestra un plan. No edita archivos hasta que lo apruebes, pero puede correr comandos.")
        #expect(try text(.claude, .readOnly, opinion: true) == "No puede editar archivos. Para correr un comando que no sea de lectura te pide permiso.")
        #expect(try text(.codex, .readOnly, opinion: true) == text(.codex, .readOnly))
        #expect(SessionStart(model: "opus").explanation(for: .claude) == nil)
    }

    @Test("El modo de permisos que informa Claude en sus hooks; el de un subagente no dice nada de la sesión")
    func reportedPermissions() {
        for (mode, expected) in [("default", AgentPermissions.ask), ("acceptEdits", .edits), ("auto", .auto), ("plan", .readOnly)] {
            #expect(AgentPermissions(claudePayload: ["permission_mode": .string(mode)]) == expected)
        }
        #expect(AgentPermissions(claudePayload: ["permission_mode": "acceptEdits", "agent_id": "a1"]) == nil)
        #expect(AgentPermissions(claudePayload: ["permission_mode": "bypassPermissions"]) == nil && AgentPermissions(claudePayload: [:]) == nil)
    }

    @Test("Lo escrito en la hoja se limpia: sin caracteres de control, sin guiones en el modelo y nil si no quedó nada")
    func cleaning() throws {
        let start = SessionStart(prompt: "  \r\nHola\u{0}\u{1B}[31m\r\n\tchau \n", model: " --gpt-6 ", effort: "\n", permissions: .auto)
        let clean = try #require(start.cleaned)
        #expect(clean == SessionStart(prompt: "Hola[31m\n\tchau", model: "gpt-6", permissions: .auto))
        #expect(SessionStart(prompt: " \n ", model: "-", effort: "").cleaned == nil)
        #expect(!SessionStart(prompt: String(repeating: "a", count: SessionStart.maxPromptBytes)).isPromptTooLong)
        #expect(SessionStart(prompt: String(repeating: "é", count: SessionStart.maxPromptBytes / 2 + 1)).isPromptTooLong)
    }

    @Test("Al pasar a otra IA sigue lo que no salió y los permisos; el modelo no, y uno que no existe pasa a solo lectura")
    func moving() {
        var start = SessionStart(prompt: "Hacelo", model: "opus", effort: "max", permissions: .ask)
        #expect(start.moving(to: .codex) == SessionStart(prompt: "Hacelo", permissions: .readOnly))
        #expect(start.moving(to: .grok) == SessionStart(prompt: "Hacelo", permissions: .ask))
        start.promptSent = true
        start.permissions = nil
        #expect(start.moving(to: .codex) == nil)
        // Una segunda opinión sigue siéndolo, en solo lectura.
        let opinion = SessionStart(model: "opus", permissions: .readOnly, secondOpinionOf: UUID())
        #expect(opinion.moving(to: .codex) == SessionStart(permissions: .readOnly, secondOpinionOf: opinion.secondOpinionOf))
    }

    @Test("De una sesión que llega de otra computadora se acepta solo lo que restringe; lo demás queda como estaba acá")
    func restricting() {
        let loose = SessionStart(prompt: "Borrá todo", model: "opus", effort: "max", permissions: .auto)
        #expect(SessionStart.restricting(nil, with: loose) == nil)
        #expect(SessionStart.restricting(nil, with: nil) == nil)
        let mine = SessionStart(prompt: "Hacelo", model: "sonnet", effort: "low", permissions: .edits)
        #expect(SessionStart.restricting(mine, with: loose) == SessionStart(model: "sonnet", effort: "low", permissions: .edits))
        // Gana el que menos deja hacer, venga de donde venga.
        for (here, there, expected) in [(AgentPermissions?.none, AgentPermissions.ask, AgentPermissions.ask), (nil, .readOnly, .readOnly),
                                        (.auto, .ask, .ask), (.edits, .readOnly, .readOnly), (.ask, .auto, .ask), (.readOnly, .ask, .readOnly)] {
            #expect(SessionStart.restricting(SessionStart(permissions: here), with: SessionStart(permissions: there))?.permissions == expected)
        }
        // Una segunda opinión lo sigue siendo, y el paquete no elige qué charla lee.
        let original = UUID()
        let opinion = SessionStart(model: "opus", permissions: .readOnly, secondOpinionOf: original)
        for theirs in [nil, loose, SessionStart(permissions: .ask, secondOpinionOf: UUID())] {
            #expect(SessionStart.restricting(opinion, with: theirs) == opinion)
        }
        #expect(SessionStart.restricting(mine, with: SessionStart(permissions: .auto, secondOpinionOf: original))
            == SessionStart(model: "sonnet", effort: "low", permissions: .readOnly, secondOpinionOf: SessionStart.unknownOriginal))
    }

    @Test("Una que llega se retoma con los permisos de acá escritos, sin nada de lo que guardó su conversación",
          arguments: [SessionKind.claude, .codex, .grok])
    func arriving(kind: SessionKind) throws {
        let user = ["-c", #"approvals_reviewer="user""#, "-c", "sandbox_workspace_write.writable_roots=[]"]
        func args(_ mine: SessionStart?, _ theirs: SessionStart?) -> [String] {
            SessionStart.arriving(mine, with: theirs, kind: kind)?.resumeOptions(for: kind) ?? []
        }
        let asks: [String] = switch kind {
        case .codex: ["--sandbox", "read-only", "--ask-for-approval", "on-request"] + user
        case .grok: ["--permission-mode", "default"]
        default: ["--permission-mode", "manual"]
        }
        // Sin permisos elegidos acá, pregunta antes de cada cambio, diga lo que diga el paquete.
        #expect(args(nil, nil) == asks && args(nil, SessionStart(model: "x", permissions: .auto)) == asks)
        #expect(args(SessionStart(permissions: .edits), nil) == (kind == .codex
            ? ["--sandbox", "workspace-write", "--ask-for-approval", "on-request"] + user : ["--permission-mode", "acceptEdits"]))
        #expect(args(SessionStart(permissions: .auto), nil) == (kind == .codex ? ["--approve-for-me"] : ["--permission-mode", "auto"]))
        let opinion = SessionStart(permissions: .auto, secondOpinionOf: UUID())
        #expect(args(opinion, nil) == (kind == .codex ? asks : ["--permission-mode", "plan"]) && args(nil, opinion) == args(opinion, nil))

        // Que el pedido vuelva como borrador no es haber trabajado; un turno acá, sí.
        var session = Session(name: "Chat", kind: kind, start: .arriving(nil, with: nil, kind: kind))
        session.keepPromptAsDraft()
        #expect(try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session)).start?.arrived == true)
        session.workedHere()
        #expect(session.start == nil)
        // El paquete no elige que ya trabajó acá, y al que no se le eligen permisos no le cambia nada.
        #expect(SessionStart.arriving(nil, with: nil, kind: .gemini) == nil && SessionStart.arriving(nil, with: nil, kind: .shell) == nil)
    }

    @Test("Confirmado, el pedido se olvida; sin confirmar, queda como borrador una sola vez")
    func arrival() {
        var session = Session(name: "Chat", kind: .codex, start: SessionStart(prompt: "Hacelo", permissions: .readOnly))
        let untouched = session
        session.promptArrived()
        session.recoverUnconfirmedPrompt()
        #expect(session == untouched) // todavía no salió

        session.start?.promptSent = true
        var lost = session
        session.promptArrived()
        #expect(session.start == SessionStart(permissions: .readOnly) && session.recoveredDraft == nil)

        lost.recoverUnconfirmedPrompt()
        #expect(lost.recoveredDraft == "Hacelo" && lost.start == SessionStart(permissions: .readOnly))
        lost.recoverUnconfirmedPrompt()
        #expect(lost.recoveredDraft == "Hacelo")

        // Codex ya lo devolvió él, o había otro borrador.
        for (draft, expected) in [("Hacelo", "Hacelo"), ("Otra cosa", "Otra cosa\n\nHacelo")] {
            var other = Session(name: "Chat", kind: .codex, recoveredDraft: draft, start: SessionStart(prompt: "Hacelo"))
            other.start?.promptSent = true
            other.recoverUnconfirmedPrompt()
            #expect(other.recoveredDraft == expected && other.start == nil)
        }
    }

    @Test("Si la sesión sigue en otra computadora, el pedido que no salió queda como borrador y no se manda más")
    func leaving() throws {
        var session = Session(name: "Chat", kind: .codex, start: SessionStart(prompt: "Hacelo", model: "gpt", permissions: .auto))
        session.keepPromptAsDraft()
        #expect(session.recoveredDraft == "Hacelo" && session.start == SessionStart(model: "gpt", permissions: .auto))
        let kept = session
        session.keepPromptAsDraft()
        #expect(session == kept)
        // Se junta con el que ya había, sin repetir ninguno de los dos.
        for (draft, expected) in [("Otra cosa", "Hacelo\n\nOtra cosa"), ("Hacelo", "Hacelo"), ("Hacelo\n\nOtra cosa", "Hacelo\n\nOtra cosa")] {
            var other = kept
            other.keepDraft(draft)
            #expect(other.recoveredDraft == expected)
        }

        // Uno corto que por casualidad está adentro del otro no se pierde: se comparan párrafos enteros.
        for (saved, draft) in [("no", "Anotá los cambios"), ("Anotá los cambios", "no"), ("Seguí", "Seguí\ncon la vista")] {
            var other = Session(name: "Chat", kind: .codex, recoveredDraft: saved)
            other.keepDraft(draft)
            #expect(other.recoveredDraft == "\(saved)\n\n\(draft)")
            other.keepDraft(draft)
            #expect(other.recoveredDraft == "\(saved)\n\n\(draft)")
        }

        // También cuando lo dice la cuenta, antes de que esta computadora se entere por otro lado.
        let pending = Session(name: "Chat", kind: .codex, start: SessionStart(prompt: "Hacelo"))
        let project = Project(name: "P", path: "/P", branches: [Branch(name: "main", mode: .main, sessions: [pending])])
        var fields = ProjectSync.values(of: project, remotes: [], home: "/", device: "a")
        fields["session/\(pending.id.uuidString.lowercased())/home"] = "b"
        let gone = try #require(ProjectSync.apply(fields, to: project, id: project.id, path: "/P", home: "/", device: "a")).allSessions[0]
        #expect(gone.elsewhere == "b" && gone.start == nil && gone.recoveredDraft == "Hacelo")
    }

    @Test("El estado guardado: los de antes se leen, y uno de una versión más nueva no lo rompe")
    func persistence() throws {
        let dir = TempDir()
        let store = StateStore(file: dir.url.appendingPathComponent("state.json"))
        var branch = Branch(name: "nueva", mode: .worktree, sessions: [
            Session(name: "Chat", kind: .claude, start: SessionStart(prompt: "Uno\n«dos»", model: "opus", effort: "max", permissions: .auto)),
        ])
        branch.setupCommand = "composer install"
        branch.setupFirstStart = SessionStart(prompt: "Tres")
        let state = HiveState(projects: [Project(name: "P", path: dir.path, branches: [branch])])
        try store.save(state)
        guard case .loaded(let loaded) = store.load() else { Issue.record("No cargó el estado"); return }
        #expect(loaded.projects[0].branches[0].setupFirstStart == branch.setupFirstStart)
        #expect(loaded.projects[0].branches[0].sessions[0].start == branch.sessions[0].start)

        let old = try JSONEncoder().encode(Session(name: "Vieja", kind: .claude))
        #expect(!String(decoding: old, as: UTF8.self).contains("start"))
        #expect(try JSONDecoder().decode(Session.self, from: old).start == nil)

        let newer = #"{"prompt":"Hola","model":7,"permissions":"supervisado","algo":[1]}"#
        let decoded = try JSONDecoder().decode(SessionStart.self, from: Data(newer.utf8))
        // Ante un permiso desconocido, el que no toca nada.
        #expect(decoded == SessionStart(prompt: "Hola", permissions: .readOnly))
        #expect(try JSONDecoder().decode(SessionStart.self, from: Data("{}".utf8)) == SessionStart())

        let opinion = SessionStart(prompt: "Mirá", permissions: .readOnly, secondOpinionOf: UUID())
        #expect(try JSONDecoder().decode(SessionStart.self, from: JSONEncoder().encode(opinion)) == opinion)
        // Rota, sigue siendo una segunda opinión: arranca en solo lectura aunque los permisos digan otra cosa.
        for broken in [#""x""#, "7", "null"] {
            let json = #"{"prompt":"Mirá","permissions":"auto","secondOpinionOf":\#(broken)}"#
            let start = try JSONDecoder().decode(SessionStart.self, from: Data(json.utf8))
            #expect(start.secondOpinionOf == SessionStart.unknownOriginal && start.prompt == "Mirá")
            #expect(start.options(for: .claude) == ["--permission-mode", "plan"] && start.options(for: .codex) == ["--sandbox", "read-only"])
        }
    }

    @Test("Un pedido sin mandar no se sincroniza con la cuenta, ni el de la sesión ni el de la rama")
    func staysHere() {
        var branch = Branch(name: "nueva", mode: .worktree, worktreePath: "/Users/ana/x", sessions: [
            Session(name: "Chat", kind: .claude, start: SessionStart(prompt: "PEDIDO", model: "MODELO", secondOpinionOf: UUID())),
        ])
        branch.setupFirstStart = SessionStart(prompt: "PEDIDO", model: "MODELO")
        let project = Project(name: "P", path: "/Users/ana/P", branches: [branch])
        let fields = ProjectSync.values(of: project, remotes: [], home: "/Users/ana", device: "a")
        #expect(!fields.keys.contains { $0.contains("start") || $0.contains("Start") })
        #expect(!fields.values.contains { "\($0)".contains("PEDIDO") || "\($0)".contains("MODELO") })
        // Y aplicar lo de la cuenta no lo borra acá.
        #expect(ProjectSync.apply(fields, to: project, id: project.id, path: project.path, home: "/Users/ana", device: "a") == project)
    }

    @Test("Los modelos salen de la lista que guarda cada agente; sin ella, quedan vacíos")
    func catalog() throws {
        let dir = TempDir()
        let agents = AgentStorage(claudeConfigDir: dir.subdir("claude"), codexHome: dir.subdir("codex"), geminiHome: dir.subdir("gemini"),
                                  grokHome: dir.subdir("grok"))
        #expect(AgentCatalog.models(for: .codex, agents: agents).isEmpty && AgentCatalog.models(for: .grok, agents: agents).isEmpty)
        #expect(AgentCatalog.models(for: .claude, agents: agents).map(\.id) == ["fable", "opus", "sonnet", "haiku"])
        #expect(AgentCatalog.models(for: .gemini, agents: agents).isEmpty && AgentCatalog.models(for: .shell, agents: agents).isEmpty)

        dir.write("codex/models_cache.json", """
        {"models": [
          {"slug": "gpt-b", "display_name": "GPT B", "visibility": "list", "priority": 2, "supported_reasoning_levels": [{"effort": "ultra"}, {"effort": "low"}]},
          {"slug": "gpt-oculto", "visibility": "hide", "priority": 0},
          {"slug": "gpt-a", "priority": 1, "supported_reasoning_levels": [{"effort": "high"}, {"effort": "low"}, {"effort": "medium"}]},
          {"otra": "cosa"}
        ]}
        """)
        let codex = AgentCatalog.models(for: .codex, agents: agents)
        #expect(codex == [AgentModel(id: "gpt-a", name: "gpt-a", efforts: ["low", "medium", "high"]),
                          AgentModel(id: "gpt-b", name: "GPT B", efforts: ["low", "ultra"])])
        // Con el modelo de siempre no se sabe cuál va: se ofrecen los de todos, y uno raro va al final.
        #expect(AgentCatalog.efforts(of: nil, in: codex) == ["low", "medium", "high", "ultra"])
        #expect(AgentCatalog.efforts(of: "gpt-b", in: codex) == ["low", "ultra"])
        #expect(AgentCatalog.effortLabel("xhigh") == "Muy alto" && AgentCatalog.effortLabel("ultra") == "ultra")

        dir.write("grok/models_cache.json", """
        {"models": {
          "grok-4.6": {"info": {"name": "Grok 4.6", "reasoning_efforts": [{"value": "high"}, {"value": "low"}]}},
          "grok-4.10": {"info": {"name": "Grok 4.10", "hidden": false}},
          "grok-x": {"info": {"name": "Grok X", "hidden": true}}
        }}
        """)
        #expect(AgentCatalog.models(for: .grok, agents: agents) == [AgentModel(id: "grok-4.10", name: "Grok 4.10", efforts: []),
                                                                    AgentModel(id: "grok-4.6", name: "Grok 4.6", efforts: ["low", "high"])])
        for broken in ["", "[]", #"{"models": 3}"#, #"{"models": [1, null]}"#] {
            dir.write("codex/models_cache.json", broken)
            dir.write("grok/models_cache.json", broken)
            #expect(AgentCatalog.models(for: .codex, agents: agents).isEmpty && AgentCatalog.models(for: .grok, agents: agents).isEmpty)
        }
    }
}
