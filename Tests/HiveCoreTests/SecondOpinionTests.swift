import Foundation
import Testing
@testable import HiveCore

/// Una sesión con una charla guardada y otra, en la misma rama, a la que se le pide una segunda opinión.
private struct OpinionFixture {
    let dir = TempDir()
    let paths: HivePaths
    let agents: AgentStorage
    let history: HistoryStore
    var original: Session
    var opinion: Session

    init(of kind: SessionKind, from reviewer: SessionKind) throws {
        paths = HivePaths(root: dir.subdir("Hive"))
        agents = AgentStorage(claudeConfigDir: dir.subdir("claude"), codexHome: dir.subdir("codex"), geminiHome: dir.subdir("gemini"),
                              grokHome: dir.subdir("grok"))
        history = HistoryStore(directory: paths.historyDir)
        original = Session(name: "Checkout", kind: kind, agentSessionId: "c-1", lastActivityAt: .reference)
        opinion = Session(name: "Segunda opinión", kind: reviewer,
                          start: SessionStart(prompt: "Opiná", permissions: .readOnly, secondOpinionOf: original.id))
        history.ensureMarkdown(session: original, place: "tienda › main")
        history.append(HistoryEntry(date: .reference, role: .user, text: "Validá el stock", agent: kind), sessionId: original.id, agentName: kind.label)
        history.append(HistoryEntry(date: .reference, role: .assistant, text: "Listo, valida stock", agent: kind), sessionId: original.id, agentName: kind.label)
    }

    func plan(historyHint: Bool = false, withOriginal: Bool = true) -> LaunchPlan {
        let branch = Branch(name: "main", mode: .main, sessions: (withOriginal ? [original] : []) + [opinion])
        return LaunchPlanner.plan(LaunchContextBuilder(
            session: opinion, project: Project(name: "tienda", path: dir.path, branches: [branch]), branch: branch, directory: dir.path,
            path: "/bin", inheritedEnvironment: [:], paths: paths, agents: agents, historyHint: historyHint, now: .reference).build())
    }

    /// Todo lo guardado de la original, byte a byte y con su fecha.
    func originalFiles() throws -> [String: Data] {
        let files = try #require(FileManager.default.enumerator(at: paths.historyDir, includingPropertiesForKeys: nil))
        var result: [String: Data] = [:]
        for case let file as URL in files where file.path.contains(original.id.uuidString) {
            guard let data = try? Data(contentsOf: file) else { continue }
            let modified = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
            result["\(file.lastPathComponent) \(modified?.timeIntervalSince1970 ?? 0)"] = data
        }
        return result
    }
}

@Suite("Segunda opinión")
struct SecondOpinionTests {
    @Test("Recibe la charla de la otra sesión y arranca en solo lectura, sin tocar el historial de la original",
          arguments: [(SessionKind.claude, SessionKind.codex), (.codex, .claude), (.grok, .claude), (.grok, .codex)])
    func launch(kind: SessionKind, reviewer: SessionKind) throws {
        let f = try OpinionFixture(of: kind, from: reviewer)
        let before = try f.originalFiles()
        #expect(before.count >= 2)
        let plan = f.plan()
        #expect(plan.args.suffix(2) == ["--", reviewer == .claude ? "Opiná " : "Opiná"] && plan.sendsPrompt)
        let mode = reviewer == .codex ? ["--sandbox", "read-only"] : ["--permission-mode", "plan"]
        let index = try #require(plan.args.firstIndex(of: mode[0]))
        #expect(plan.args[index + 1] == mode[1])
        let context = try #require(plan.args.first { $0.contains("segunda opinión") })
        #expect(context.contains("«Checkout»") && context.contains(kind.label))
        #expect(context.contains("Validá el stock") && context.contains("Listo, valida stock"))
        #expect(context.contains(f.history.markdownURL(f.original.id).path))
        // El historial que escribe es el suyo.
        #expect(plan.environment["HIVE_HISTORY_FILE"] == f.history.markdownURL(f.opinion.id).path)
        #expect(!f.history.load(f.opinion.id).contains { $0.text.contains("stock") })
        #expect(try f.originalFiles() == before)
    }

    @Test("Claude arranca y vuelve con ajustes que le sacan las herramientas de edición y preguntan antes de otros comandos", arguments: [false, true])
    func claudeReadOnly(usage: Bool) throws {
        let f = try OpinionFixture(of: .codex, from: .claude)
        try EventBridge.install(paths: f.paths)
        func arguments(_ session: Session, resuming: Bool) -> [String] {
            LaunchPlanner.plan(LaunchContext(
                session: session, project: Project(name: "tienda", path: f.dir.path), branch: Branch(name: "main", mode: .main), directory: f.dir.path,
                path: "/bin", inheritedEnvironment: [:], paths: f.paths, claudeConversationExists: resuming, claudeUsage: usage)).args
        }
        func settings(_ session: Session, resuming: Bool) throws -> JSONValue {
            let args = arguments(session, resuming: resuming)
            let index = try #require(args.firstIndex(of: "--settings"))
            return try #require(JSONValue.parse(try Data(contentsOf: URL(fileURLWithPath: args[index + 1]))))
        }
        for resuming in [false, true] {
            let args = arguments(f.opinion, resuming: resuming)
            #expect(args.contains(resuming ? "--resume" : "--session-id"))
            #expect(args[try #require(args.firstIndex(of: "--permission-mode")) + 1] == "plan")
            let readOnly = try settings(f.opinion, resuming: resuming)
            #expect(readOnly["permissions"]?["deny"]?.array?.compactMap(\.string) == ["Edit", "Write", "NotebookEdit"])
            #expect(readOnly["permissions"]?["disableBypassPermissionsMode"]?.string == "disable")
            #expect(readOnly["useAutoModeDuringPlan"]?.asBool == false)
            // Lo demás, igual que en cualquier sesión.
            let usual = try settings(Session(name: "Chat", kind: .claude, start: SessionStart(permissions: .readOnly)), resuming: resuming)
            #expect(usual["permissions"] == nil && usual["useAutoModeDuringPlan"] == nil)
            #expect(readOnly["hooks"] == usual["hooks"] && readOnly["statusLine"] == usual["statusLine"] && (usual["statusLine"] != nil) == usage)
        }
    }

    @Test("También lee lo último que la otra IA todavía no le pasó a Hive")
    func liveTranscript() throws {
        var f = try OpinionFixture(of: .claude, from: .codex)
        f.dir.write("claude/projects/-tienda/c-1.jsonl", AHFixtures.claudeTranscript)
        #expect(f.plan().args.contains { $0.contains("Voy a revisar el checkout primero.") })
        // Una conversación que ya no está en disco no molesta.
        f.original.agentSessionId = "otra"
        #expect(f.plan().args.contains { $0.contains("Listo, valida stock") && !$0.contains("Voy a revisar") })
    }

    @Test("Con el pedido ya mandado sigue sabiendo de qué charla se trata; si la original se eliminó, es una sesión más")
    func later() throws {
        var f = try OpinionFixture(of: .claude, from: .codex)
        f.opinion.start?.promptSent = true
        f.opinion.promptArrived()
        #expect(f.opinion.start == SessionStart(permissions: .readOnly, secondOpinionOf: f.original.id))
        let resumed = f.plan()
        #expect(!resumed.sendsPrompt && resumed.args.contains { $0.contains("Listo, valida stock") })
        let alone = f.plan(historyHint: true, withOriginal: false)
        #expect(!alone.args.contains { $0.contains("segunda opinión") } && alone.args.contains { $0.contains("No lo leas por defecto") })
        // Lo que no cambia: sigue sin poder tocar archivos.
        #expect(alone.args.contains("read-only"))
    }

    @Test("Si la segunda opinión pasa a otra IA, recibe lo suyo y la charla de la que opina")
    func switched() throws {
        var f = try OpinionFixture(of: .claude, from: .codex)
        f.history.append(HistoryEntry(date: .reference, role: .assistant, text: "Falta el caso sin stock", agent: .codex), sessionId: f.opinion.id, agentName: "Codex")
        f.opinion.kind = .grok
        f.opinion.handoffFrom = .codex
        f.opinion.start = f.opinion.start?.moving(to: .grok)
        let context = try #require(f.plan().args.first { $0.contains("cambió de Codex a vos") })
        #expect(context.contains("Falta el caso sin stock") && context.contains("Listo, valida stock"))
    }

    @Test("Se le pide a la otra IA, si ya hay una charla y la sesión vive acá")
    func availability() {
        func agents(_ kind: SessionKind, _ change: (inout Session) -> Void = { _ in }) -> [SessionKind] {
            var session = Session(name: "S", kind: kind, lastActivityAt: .reference)
            change(&session)
            return session.secondOpinionAgents
        }
        #expect(agents(.claude) == [.codex] && agents(.codex) == [.claude] && agents(.grok) == [.codex, .claude])
        #expect(agents(.gemini).isEmpty && agents(.shell).isEmpty)
        #expect(agents(.claude) { $0.lastActivityAt = nil }.isEmpty)
        #expect(agents(.claude) { $0.elsewhere = "otra" }.isEmpty)
    }

    @Test("Su nombre dice qué es, y dos en la misma rama se distinguen")
    func names() {
        var branch = Branch(name: "main", mode: .main)
        for expected in ["Segunda opinión", "Segunda opinión 2", "Segunda opinión 3"] {
            #expect(branch.nextSecondOpinionName == expected)
            branch.sessions.append(Session(name: expected, kind: .codex))
        }
        #expect(!SessionTitle.canRename(branch.sessions[1]))
    }
}
