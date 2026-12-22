import Foundation
import Testing
@testable import HiveCore

/// Lo que llega de otra computadora no puede escribir fuera de su lugar, ni colar opciones de git o del
/// agente (`docs/specs/seguridad-cuenta.md`, A1 y A3).
@Suite("Lo que llega de otra computadora se revisa")
struct HandoffSafetyTests {
    @Test("Rutas relativas: sin salirse, sin absolutas, sin partes raras")
    func relativePaths() {
        for good in ["a.jsonl", "abc/subagents/agent-1.jsonl", "sessions/%2FUsers%2Fana/x.json", "con espacio/ñ.txt", "..a/b..", ".oculto"] {
            #expect(Handoff.isSafeRelativePath(good), "\(good)")
        }
        for bad in ["", "/etc/passwd", "../x", "a/../../x", "a/./b", "a//b", "a/", "..", ".", "a/b\u{0}c", "a\nb",
                    String(repeating: "a", count: 256), String(repeating: "a/", count: 600) + "a"] {
            #expect(!Handoff.isSafeRelativePath(bad), "\(bad.prefix(40))")
        }
    }

    @Test("Ids de conversación: letras, números, guiones, puntos y guiones bajos, sin empezar con guion")
    func identifiers() {
        for good in [UUID().uuidString.lowercased(), "019a-thread", "c-1", "a", "rollout_2026.11"] {
            #expect(Handoff.isSafeIdentifier(good), "\(good)")
        }
        for bad in ["", "--dangerously-skip-permissions", "-x", "../x", "a/b", "a..b", "a b", "ñandú", ".oculto",
                    String(repeating: "a", count: 129)] {
            #expect(!Handoff.isSafeIdentifier(bad), "\(bad)")
        }
    }

    @Test("Remotos: los de siempre sí; opciones y transportes que corren comandos no")
    func remotes() {
        for good in ["https://github.com/ana/tienda.git", "git@github.com:ana/tienda.git", "ssh://git@host/x.git",
                     "/Users/ana/repos/tienda.git", "file:///tmp/x.git", "git://host/x"] {
            #expect(Handoff.isSafeRemote(good), "\(good)")
        }
        for bad in ["", "--upload-pack=touch /tmp/x", "-u", "ext::sh -c touch% /tmp/x", "fd::3", "ext://x", "evil://x",
                    "https://host/x\nfoo"] {
            #expect(!Handoff.isSafeRemote(bad), "\(bad)")
        }
    }

    @Test("El agente con el que llega: solo los cambios que hace «Continuar con otra IA», y una segunda opinión nunca sin solo lectura")
    func agents() {
        func accepts(_ kind: SessionKind, opinion: Bool = false, replacing mine: Session? = nil) -> Bool {
            let session = Session(name: "Chat", kind: kind, start: opinion ? SessionStart(secondOpinionOf: UUID()) : nil)
            let item = HandoffItem(project: HandoffProject(id: UUID(), name: "P", path: "/p", remotes: [], isScratch: false, color: nil, icon: nil, commands: []),
                                   branch: HandoffBranch(id: UUID(), name: "main", mode: .main, worktreePath: nil, color: nil),
                                   session: session, directory: "/p", code: nil, files: [])
            return (try? Handoff.validateAgent(item, replacing: mine)) != nil
        }
        for kind in SessionKind.allCases {
            let restricts = [.claude, .codex, .grok].contains(kind)
            #expect(accepts(kind) && accepts(kind, replacing: Session(name: "Chat", kind: kind)))
            #expect(accepts(kind, opinion: true) == restricts, "\(kind)")
            // Alcanza con que acá se sepa que lo es, aunque el paquete no lo diga.
            #expect(accepts(kind, replacing: Session(name: "Chat", kind: .codex, start: SessionStart(secondOpinionOf: UUID()))) == restricts)
            #expect(accepts(kind, replacing: Session(name: "Chat", kind: .claude)) == restricts)
            #expect(accepts(kind, replacing: Session(name: "Terminal", kind: .shell)) == (kind == .shell))
        }
    }

    @Test("Dentro de la carpeta personal: absoluta, sin . ni ..")
    func insideHome() {
        #expect(Handoff.isInside("/Users/ana/Herd/tienda", home: "/Users/ana"))
        #expect(Handoff.isInside("/Users/ana/Herd/tienda", home: "/Users/ana/"))
        #expect(!Handoff.isInside("/Users/ana", home: "/Users/ana"))
        #expect(!Handoff.isInside("/Users/anabel/x", home: "/Users/ana"))
        #expect(!Handoff.isInside("/Users/ana/../bob/x", home: "/Users/ana"))
        #expect(!Handoff.isInside("/etc/x", home: "/Users/ana"))
        #expect(!Handoff.isInside("Herd/x", home: "/Users/ana"))
    }

    @Test("Un proyecto de otra computadora va en una carpeta de proyectos, no donde un archivo cambia otro programa")
    func projectFolder() {
        let home = "/Users/ana"
        for path in ["Herd/tienda", "Herd/tienda.worktrees/pago", "Documents/x.y/z", "Herd/tienda/.claude/worktrees/pago"] {
            #expect(Handoff.isProjectFolder("\(home)/\(path)", home: home), "\(path)")
        }
        for path in [".ssh", ".config/git", ".claude/skills/x", ".claude/worktrees/x", "Library/LaunchAgents", "library/x", "LIBRARY/x",
                     "Herd/tienda/.git/hooks", "Herd/tienda/.claude/skills", "Herd/tienda/.claude/worktrees", "Herd/../.ssh"] {
            #expect(!Handoff.isProjectFolder("\(home)/\(path)", home: home), "\(path)")
        }
        #expect(!Handoff.isProjectFolder("/tmp/x", home: home))
    }

    @Test("Cada archivo de una conversación va solo donde su agente guarda esa conversación")
    func conversationPlaces() {
        let session = UUID(), id = "0199a1b2-c3d4-7000-8000-abcdefabcdef"
        func ok(_ path: String, _ place: HandoffFile.Place, id: String? = id) -> Bool {
            Handoff.belongs(path, to: place, session: session, conversation: id)
        }
        #expect(ok("\(id).jsonl", .claude))
        #expect(ok("\(id)/subagents/agent-1.jsonl", .claude))
        #expect(ok("sessions/2026/12/22/rollout-2026-12-22T10-00-00-\(id).jsonl", .codex))
        #expect(ok("archived_sessions/rollout-2026-12-22T10-00-00-\(id).jsonl", .codex))
        #expect(ok("sessions/%2FUsers%2Fana/\(id)/chat.json", .grok))
        #expect(ok("sessions/%2FUsers%2Fana/\(id).json", .grok))
        for name in [".jsonl", ".md", ".full.jsonl", ".segments.json"] { #expect(ok(session.uuidString + name, .history)) }

        for (path, place) in [("config.toml", HandoffFile.Place.codex), ("sessions/config.toml", .codex), ("hooks.json", .codex),
                              ("sessions/rollout-otra.jsonl", .codex), ("prompts/rollout-x-\(id).jsonl", .codex),
                              ("hooks/otro.json", .grok), ("\(id)/x.json", .grok), ("sessions/otra/chat.json", .grok),
                              ("otra.jsonl", .claude), ("settings.json", .claude), ("\(id).md", .claude),
                              ("\(UUID().uuidString).jsonl", .history), ("\(session.uuidString)/x.jsonl", .history), ("otro.json", .history)] {
            #expect(!ok(path, place), "\(place.rawValue)/\(path)")
        }
        #expect(!ok("\(id).jsonl", .claude, id: nil), "sin conversación no hay archivos del agente")
    }

    @Test("Un enlace simbólico adentro que apunta afuera no deja salir")
    func symlinkEscape() throws {
        let dir = TempDir("hive-safety")
        let base = dir.subdir("base")
        let outside = dir.subdir("afuera")
        try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("enlace"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("roto"),
                                                   withDestinationURL: dir.url.appendingPathComponent("no-existe"))
        #expect(throws: HandoffError.self) { try Handoff.inside(base, "enlace/x.jsonl") }
        #expect(throws: HandoffError.self) { try Handoff.inside(base, "roto/x.jsonl") }
        #expect(throws: HandoffError.self) { try Handoff.inside(base, "../afuera/x.jsonl") }
        #expect(try Handoff.inside(base, "nuevo/x.jsonl") == base.appendingPathComponent("nuevo/x.jsonl"))
        // El archivo mismo puede ser un enlace: la instalación lo corre a un costado antes de escribir.
        #expect(try Handoff.inside(base, "enlace") == base.appendingPathComponent("enlace"))
    }

    // MARK: - Paquetes tramposos

    func package(_ world: HandoffWorld) throws -> (HandoffPackage, HandoffItem) {
        let office = world.office
        let repo = world.clone(on: office, "Herd/tienda")
        let conversation = UUID().uuidString.lowercased()
        writeText(office.claudeTranscript(conversation, directory: repo).path, #"{"cwd":"\#(repo)"}"# + "\n")
        let session = Session(name: "Pago", kind: .claude, agentSessionId: conversation)
        let project = Project(name: "tienda", path: repo, branches: [Branch(name: "main", mode: .main, sessions: [session])])
        let result = try office.exporter.export([.init(project: project, branch: project.branches[0], session: session)],
                                                machine: office.machine, to: world.root)
        let package = try #require(result.package)
        return (package, try #require(package.manifest.items.first))
    }

    @Test("Un paquete con rutas que se salen, un id raro o un remoto con opciones no se instala", arguments: 0..<8)
    func tamperedItem(variant: Int) throws {
        let world = HandoffWorld()
        let (package, original) = try package(world)
        var item = original
        let escaped = (world.house.home as NSString).appendingPathComponent("escapado.txt")
        switch variant {
        case 0: item.files[0].path = "../../../home/escapado.txt"
        case 1: item.files[0].path = escaped
        case 2: item.files[0].stored = "../../../../manifest.json"
        case 3: item.session.agentSessionId = "--dangerously-skip-permissions"
        case 5: item.files[0].place = .codex; item.files[0].path = "config.toml"
        case 6: item.files[0].place = .grok; item.files[0].path = "hooks/otro.json"
        case 4: item.project.remotes = ["--upload-pack=touch \(escaped)"]
        default: item.code = HandoffCode(branch: "main", head: "", snapshot: nil, tree: "", upstream: nil,
                                         bundle: "../../../../etc/passwd", bundleSize: nil, changedFiles: 0, unpushedCommits: 0)
        }
        let house = world.house
        #expect(throws: HandoffError.self) {
            try house.importer.importItem(item, from: package.url, placement: .init(repository: .clone(url: world.remote, path: house.path("Herd/tienda"))))
        }
        #expect(!FileManager.default.fileExists(atPath: escaped))
        #expect(!FileManager.default.fileExists(atPath: house.path("Herd/tienda")), "no llega a clonar")
    }

    @Test("Un proyecto que iría fuera de la carpeta personal no se clona ni se usa")
    func projectOutsideHome() throws {
        let world = HandoffWorld()
        let (_, original) = try package(world)
        for path in ["/tmp/havebee-\(UUID().uuidString)/tienda", world.office.home + "/../../afuera/tienda"] {
            var item = original
            item.project.path = path
            #expect(throws: HandoffError.self) { try world.house.importer.locate(item, from: world.office.machine, known: []) }
        }
    }

    @Test("Tamaños tramposos en la lista del paquete no cierran la app", arguments: [
        #"[{"path":"a","size":9223372036854775807},{"path":"b","size":1}]"#,
        #"[{"path":"a","size":2},{"path":"b","size":-1}]"#,
        #"[{"path":"a","size":-1},{"path":"b","size":2}]"#,
    ])
    func trickySizes(list: String) {
        let target = TempDir("hive-transfer").url.appendingPathComponent("destino")
        #expect(throws: HandoffError.self) { try TransferPackage.unpack(Data("x".utf8), list: list, into: target) }
        #expect(!FileManager.default.fileExists(atPath: target.appendingPathComponent("a").path))
    }

    @Test("Un head con números al máximo no se acepta (sumarle uno cerraría la app)")
    func headAtTheLimit() throws {
        let key = AccountKey.generate()
        let object = UUID()
        for (generation, clock) in [(UInt64.max, UInt64(1)), (UInt64(1), UInt64.max), (UInt64(1) << 53, UInt64(1))] {
            let sealed = try ObjectVault.write(Data("hola".utf8), object: object, generation: generation, firstPart: 0,
                                               chain: ObjectVault.chainStart(object, generation), clock: clock, sizeBefore: 0,
                                               meta: [:], key: key, random: Vault.random)
            #expect(throws: VaultError.tampered) { try ObjectVault.openHead(sealed.head, object: object, last: nil, key: key) }
        }
        let fine = try ObjectVault.replace(Data("hola".utf8), object: object, after: nil, meta: [:], key: key, random: Vault.random)
        #expect(try ObjectVault.openHead(fine.head, object: object, last: nil, key: key).size == 4)
    }
}
