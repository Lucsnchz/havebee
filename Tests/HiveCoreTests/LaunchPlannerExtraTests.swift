import Foundation
import Testing
@testable import HiveCore

@Suite("Lanzamiento: pantalla alternativa, Gemini, Android y uso de Claude")
struct LaunchPlannerExtraTests {
    let paths = HivePaths(root: URL(fileURLWithPath: "/datos/Hive"))

    func context(_ kind: SessionKind, agentId: String? = nil, home: String = "/Users/yo",
                 configure: (inout LaunchContext) -> Void = { _ in }) -> LaunchContext {
        var ctx = LaunchContext(
            session: Session(name: "Sesión", kind: kind, agentSessionId: agentId),
            project: Project(name: "app", path: "/code/app"), branch: Branch(name: "main", mode: .main),
            directory: "/code/app", path: "/bin:/usr/bin", inheritedEnvironment: ["HOME": home],
            paths: paths, historyHint: false, newAgentId: "nuevo")
        configure(&ctx)
        return ctx
    }

    static let altScreen = "--no-alt-screen"

    @Test("Codex arranca sin pantalla alternativa si el ajuste está prendido, también al reanudar")
    func codexAltScreen() {
        let fresh = LaunchPlanner.plan(context(.codex))
        #expect(fresh.args.contains(Self.altScreen))

        let resumed = LaunchPlanner.plan(context(.codex, agentId: "t-1"))
        #expect(resumed.args.first == "resume")
        #expect(resumed.args.contains(Self.altScreen))
        #expect(resumed.args.last == "t-1") // las opciones van antes del thread

        let off = LaunchPlanner.plan(context(.codex, agentId: "t-1") { $0.claudeInline = false })
        #expect(!off.args.contains(Self.altScreen))
        // Claude sigue con su variable de entorno, no con argumentos.
        #expect(!LaunchPlanner.plan(context(.claude)).args.contains(Self.altScreen))
    }

    @Test("Codex: las opciones sueltas reemplazan a los -c, y --no-daemon va solo si esa versión lo conoce")
    func codexOwnOptions() throws {
        for thread in [nil, "t-1"] {
            let args = LaunchPlanner.plan(context(.codex, agentId: thread) { $0.codexTakesNoDaemon = true }).args
            #expect(!args.contains { $0.contains("alternate_screen") })
            #expect(args.filter { $0 == "--no-daemon" }.count == 1)
            // El aviso de fin de turno sigue yendo por -c: no hay otra manera sin escribir en ~/.codex.
            let notify = try #require(args.firstIndex { $0.hasPrefix("notify=") })
            #expect(args[notify - 1] == "-c")
            // Las opciones van antes del thread que retoma.
            if let thread { #expect(args.last == thread) }
            #expect(!LaunchPlanner.plan(context(.codex, agentId: thread)).args.contains("--no-daemon"))
        }
    }

    @Test("La versión de Codex se lee de lo que contesta; si no se entiende, no se supone nada")
    func codexVersion() {
        #expect(CodexVersion(output: "codex-cli 0.179.0\n")?.takesNoDaemon == true)
        #expect(CodexVersion(output: "codex-cli 0.156.0")?.takesNoDaemon == true)
        #expect(CodexVersion(output: "codex-cli 0.155.2")?.takesNoDaemon == false)
        #expect(CodexVersion(output: "codex-cli 1.0.0")?.takesNoDaemon == true)
        #expect(CodexVersion(output: "codex-cli 0.180.0-alpha.3")?.takesNoDaemon == true)
        for odd in ["", "codex-cli", "command not found", "codex-cli dev"] { #expect(CodexVersion(output: odd) == nil) }
    }

    @Test("LaunchContextBuilder le pregunta la versión al Codex del PATH de la sesión", arguments: ["0.179.0", "0.150.0", nil])
    func builderAsksCodexVersion(_ version: String?) throws {
        let root = TempDir("hive-codex-version")
        let bin = root.subdir("bin")
        if let version {
            // Contesta solo a --version: cualquier otra cosa sería lanzarlo de verdad.
            let script = root.write("bin/codex", "#!/bin/sh\n[ \"$*\" = --version ] && echo \"codex-cli \(version)\"\n")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }
        let repo = root.subdir("repo").path
        let agents = AgentStorage(claudeConfigDir: root.subdir("claude"), codexHome: root.subdir("codex"), geminiHome: root.subdir("gemini"))
        func build(_ kind: SessionKind) -> LaunchContext {
            LaunchContextBuilder(session: Session(name: "S", kind: kind), project: Project(name: "app", path: repo),
                                 branch: Branch(name: "main", mode: .main), directory: repo, path: "\(bin.path):/usr/bin:/bin",
                                 inheritedEnvironment: [:], paths: HivePaths(root: root.url.appendingPathComponent("Hive")),
                                 agents: agents, historyHint: false).build()
        }
        #expect(build(.codex).codexTakesNoDaemon == (version == "0.179.0"))
        #expect(!build(.claude).codexTakesNoDaemon)
    }

    @Test("Gemini: el chat guardado le gana al encontrado en la carpeta")
    func geminiSavedWins() {
        let saved = LaunchPlanner.plan(context(.gemini, agentId: "g-propio") { $0.discoveredAgentId = "g-ajeno" })
        #expect(saved.args == ["--resume", "g-propio"])
        #expect(saved.agentSessionId == "g-propio")
        let discovered = LaunchPlanner.plan(context(.gemini) { $0.discoveredAgentId = "g-nuevo" })
        #expect(discovered.args == ["--resume", "g-nuevo"])
    }

    @Test("Con el SDK de Android instalado, define ANDROID_HOME y suma platform-tools al PATH")
    func androidHome() {
        let home = TempDir("hive-home")
        let without = SessionEnvironment.base(inherited: ["HOME": home.path], directory: "/d", path: "/bin")
        #expect(without["ANDROID_HOME"] == nil)
        #expect(without["PATH"] == "/bin")

        _ = home.subdir("Library/Android/sdk/platform-tools")
        let sdk = home.url.appendingPathComponent("Library/Android/sdk").path
        let with = SessionEnvironment.base(inherited: ["HOME": home.path], directory: "/d", path: "/bin:/usr/bin")
        #expect(with["ANDROID_HOME"] == sdk)
        #expect(with["PATH"] == "/bin:/usr/bin:\(sdk)/platform-tools")

        // Si ya lo tenías definido, se respeta tal cual.
        let mine = SessionEnvironment.base(inherited: ["HOME": home.path, "ANDROID_HOME": "/otro/sdk"], directory: "/d", path: "/bin")
        #expect(mine["ANDROID_HOME"] == "/otro/sdk")
        #expect(mine["PATH"] == "/bin")
        // Las sesiones también lo reciben.
        let plan = LaunchPlanner.plan(context(.shell, home: home.path))
        #expect(plan.environment["ANDROID_HOME"] == sdk)
        // Sin HOME no se busca nada.
        #expect(SessionEnvironment.base(inherited: [:], directory: "/d", path: "/bin")["ANDROID_HOME"] == nil)
    }

    @Test("claudeUsage elige los ajustes con statusLine y encadena el del usuario")
    func claudeUsage() throws {
        func settingsArg(_ plan: LaunchPlan) throws -> String {
            let index = try #require(plan.args.firstIndex(of: "--settings"))
            return plan.args[index + 1]
        }
        let off = LaunchPlanner.plan(context(.claude) { $0.claudeUserStatusLine = "~/.claude/statusline.sh" })
        #expect(try settingsArg(off) == "/datos/Hive/claude-settings.json")
        #expect(off.environment["HIVE_USER_STATUSLINE"] == nil)

        let on = LaunchPlanner.plan(context(.claude) { $0.claudeUsage = true })
        #expect(try settingsArg(on) == "/datos/Hive/claude-settings-usage.json")
        #expect(on.environment["HIVE_USER_STATUSLINE"] == nil)

        let chained = LaunchPlanner.plan(context(.claude) {
            $0.claudeUsage = true
            $0.claudeUserStatusLine = "  npx ccstatusline  "
        })
        #expect(chained.environment["HIVE_USER_STATUSLINE"] == "npx ccstatusline")
        let blank = LaunchPlanner.plan(context(.claude) { $0.claudeUsage = true; $0.claudeUserStatusLine = " " })
        #expect(blank.environment["HIVE_USER_STATUSLINE"] == nil)
        // Un HIVE_USER_STATUSLINE heredado no se cuela.
        let inherited = LaunchPlanner.plan(context(.claude) { $0.inheritedEnvironment["HIVE_USER_STATUSLINE"] = "viejo" })
        #expect(inherited.environment["HIVE_USER_STATUSLINE"] == nil)
    }

    @Test("Contestar permisos desde el Inicio: apagado no cambia nada; prendido, Claude arranca con el hook que espera")
    func answersPermissions() throws {
        let opinion = SessionStart(prompt: "Revisá", secondOpinionOf: UUID())
        for (usage, start) in [(false, nil), (true, nil), (false, opinion), (true, opinion)] as [(Bool, SessionStart?)] {
            var ctx = context(.claude) { $0.claudeUsage = usage; $0.session.start = start }
            let off = LaunchPlanner.plan(ctx)
            ctx.answersPermissions = true
            let on = LaunchPlanner.plan(ctx)
            let index = try #require(off.args.firstIndex(of: "--settings")) + 1
            #expect(!off.environment.keys.contains { $0.contains("PERMISSION") })
            #expect(on.args[index] == String(off.args[index].dropLast(".json".count)) + "-permissions.json")
            #expect(on.environment["HIVE_PERMISSION_BIN"] == "/datos/Hive/bin/hive-permission")
            #expect(on.environment["HIVE_PERMISSION_DIR"] == "/datos/Hive/permissions")
            // Es lo único que cambia.
            #expect(on.args.enumerated().filter { $0.offset != index }.map(\.element) == off.args.enumerated().filter { $0.offset != index }.map(\.element))
            #expect(on.environment.filter { !$0.key.hasPrefix("HIVE_PERMISSION_") } == off.environment)
        }
        for kind in [SessionKind.codex, .grok, .gemini] {
            #expect(!LaunchPlanner.plan(context(kind) { $0.answersPermissions = true }).environment.keys.contains { $0.contains("PERMISSION") })
        }
    }

    @Test("LaunchContextBuilder: con el uso de Claude prendido busca el statusLine del usuario; apagado, ni lo mira")
    func builderClaudeUsage() {
        let root = TempDir("hive-builder")
        let claudeDir = root.subdir("claude")
        root.write("claude/settings.json", #"{"statusLine": {"type": "command", "command": "~/.claude/statusline.sh"}}"#)
        let repo = root.subdir("repo").path
        let agents = AgentStorage(claudeConfigDir: claudeDir, codexHome: root.subdir("codex"), geminiHome: root.subdir("gemini"))
        func build(_ kind: SessionKind, usage: Bool, answersPermissions: Bool = false) -> LaunchContext {
            LaunchContextBuilder(session: Session(name: "S", kind: kind), project: Project(name: "app", path: repo),
                                 branch: Branch(name: "main", mode: .main), directory: repo, path: "/bin",
                                 inheritedEnvironment: [:], paths: HivePaths(root: root.url.appendingPathComponent("Hive")),
                                 agents: agents, historyHint: false, claudeUsage: usage, answersPermissions: answersPermissions).build()
        }
        let on = build(.claude, usage: true)
        #expect(on.claudeUsage)
        #expect(on.claudeUserStatusLine == "~/.claude/statusline.sh")
        #expect(LaunchPlanner.plan(on).environment["HIVE_USER_STATUSLINE"] == "~/.claude/statusline.sh")
        let off = build(.claude, usage: false)
        #expect(!off.claudeUsage && off.claudeUserStatusLine == nil)
        #expect(!off.answersPermissions && build(.claude, usage: false, answersPermissions: true).answersPermissions)
        // Solo Claude tiene statusLine.
        #expect(build(.codex, usage: true).claudeUserStatusLine == nil)
        // Por defecto, apagado.
        #expect(!LaunchContextBuilder(session: Session(name: "S", kind: .claude), project: Project(name: "app", path: repo),
                                      branch: Branch(name: "main", mode: .main), directory: repo, path: "/bin",
                                      inheritedEnvironment: [:], paths: HivePaths(root: root.url), agents: agents).claudeUsage)
    }
}
