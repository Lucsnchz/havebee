import Foundation
import Testing
@testable import HiveCore

@Suite("Si una IA va a preguntar si confiás en la carpeta")
struct FolderTrustTests {
    private let dir = TempDir("hive-trust")
    private var home: URL { dir.url }
    private var agents: AgentStorage {
        AgentStorage(claudeConfigDir: home.appendingPathComponent(".claude"), codexHome: home.appendingPathComponent(".codex"), geminiHome: home.appendingPathComponent(".gemini"))
    }

    private func asks(_ kind: SessionKind, _ path: String, _ agents: AgentStorage? = nil) -> Bool {
        FolderTrust.isPending(kind, in: path, agents: agents ?? self.agents, home: home)
    }

    @Test("Claude: solo cuenta la que aceptaste, en el proyecto o más arriba")
    func claude() {
        dir.write(".claude.json", #"{"projects": {"/p/tienda": {"hasTrustDialogAccepted": true}, "/p/api": {"hasTrustDialogAccepted": false}, "/varios": {"hasTrustDialogAccepted": true}}}"#)
        #expect(!asks(.claude, "/p/tienda") && !asks(.claude, "/varios/panel"))
        #expect(asks(.claude, "/p/api") && asks(.claude, "/p/tienda-nueva") && asks(.claude, "/p"))
    }

    @Test("Claude con otra carpeta de configuración: la lee de ahí")
    func claudeElsewhere() {
        dir.write(".claude.json", #"{"projects": {"/p/tienda": {"hasTrustDialogAccepted": true}}}"#)
        dir.write("otra/.claude.json", #"{"projects": {}}"#)
        let other = AgentStorage(claudeConfigDir: home.appendingPathComponent("otra"), codexHome: agents.codexHome, geminiHome: agents.geminiHome)
        #expect(!asks(.claude, "/p/tienda") && asks(.claude, "/p/tienda", other))
    }

    @Test("Codex: ya contestaste si el proyecto figura, con cualquiera de las dos comillas")
    func codex() {
        dir.write(".codex/config.toml", "model = \"x\"\n\n[projects.\"/p/tienda\"]\ntrust_level = \"trusted\"\n\n[projects.'/p/api']\ntrust_level = \"untrusted\"\n")
        #expect(!asks(.codex, "/p/tienda") && !asks(.codex, "/p/api"))
        #expect(asks(.codex, "/p/tienda-nueva") && asks(.codex, "/p"))
    }

    @Test("Sin poder leerlo, o con otra IA, no se avisa nada")
    func unknown() {
        #expect(!asks(.claude, "/p/tienda") && !asks(.codex, "/p/tienda") && !asks(.grok, "/p/tienda"))
        dir.write(".claude.json", "esto no es JSON")
        #expect(!asks(.claude, "/p/tienda"))
    }
}
