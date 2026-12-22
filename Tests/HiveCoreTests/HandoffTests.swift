import Foundation
import Testing
@testable import HiveCore

/// Una Mac de prueba: su carpeta personal, las carpetas de los agentes y el historial de Havebee.
final class TestMac: @unchecked Sendable {
    let dir = TempDir("hive-mac")
    let home: String
    let agents: AgentStorage
    let history: URL
    let machine: HandoffMachine

    init(_ name: String) {
        home = dir.subdir("home").path
        agents = AgentStorage(claudeConfigDir: dir.subdir("claude"), codexHome: dir.subdir("codex"),
                              geminiHome: dir.subdir("gemini"), grokHome: dir.subdir("grok"))
        history = dir.subdir("history")
        machine = HandoffMachine(id: UUID(), name: name, home: home)
    }

    var exporter: HandoffExporter { HandoffExporter(agents: agents, historyDir: history, workDir: dir.subdir("work")) }
    var importer: HandoffImporter {
        var importer = HandoffImporter(agents: agents, historyDir: history, backupsDir: dir.subdir("backups"), workDir: dir.subdir("work"), home: home)
        importer.allowsLocalRemotes = true
        return importer
    }

    func path(_ relative: String) -> String { (home as NSString).appendingPathComponent(relative) }

    /// El transcript de Claude de una conversación en una carpeta, como lo guarda Claude.
    func claudeTranscript(_ id: String, directory: String) -> URL {
        agents.claudeConfigDir.appendingPathComponent("projects").appendingPathComponent(Handoff.claudeProjectFolder(directory))
            .appendingPathComponent("\(id).jsonl")
    }
}

/// Dos Macs (la de la oficina y la de casa), un remoto compartido y la carpeta que sincronizan.
final class HandoffWorld: @unchecked Sendable {
    let shared = TempDir("hive-handoff")
    let office = TestMac("Mac de la oficina")
    let house = TestMac("Mac de casa")
    let remote: String
    let root: URL

    init() {
        remote = shared.subdir("tienda.git").path
        root = shared.subdir("iCloud/Havebee/Sesiones en camino")
        let seed = shared.subdir("seed").path
        runSh("git init -q -b main && printf '# Tienda\\n' > README.md && printf '.env\\n' > .gitignore && git add -A && git commit -q -m Inicio", in: seed)
        runSh("git init -q --bare -b main \(shellQuote(remote)) && git -C \(shellQuote(seed)) push -q \(shellQuote(remote)) main", in: shared.path)
    }

    /// Clona el remoto en `relative` dentro de la carpeta personal de esa Mac.
    func clone(on mac: TestMac, _ relative: String) -> String {
        let path = mac.path(relative)
        try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        runSh("git clone -q \(shellQuote(remote)) \(shellQuote(path))", in: shared.path)
        return path
    }
}

@discardableResult
func runSh(_ command: String, in cwd: String) -> CommandResult {
    let r = ProcessCommandRunner().run("/bin/sh", ["-c", command], cwd: cwd, environment: [
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.com",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.com", "GIT_CONFIG_NOSYSTEM": "1",
    ])
    if !r.ok { Issue.record("Falló: \(command)\n\(r.errorMessage)") }
    return r
}

func writeText(_ path: String, _ text: String) {
    try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try! text.write(toFile: path, atomically: true, encoding: .utf8)
}

func readText(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

@Suite("Seguir en otro dispositivo")
struct HandoffTests {
    // MARK: - Piezas

    @Test("El mismo repo se reconoce con ssh, https o una ruta, con o sin .git")
    func remotes() {
        #expect(Handoff.normalizedRemote("git@gitlab.com:vos/tienda.git") == "gitlab.com/vos/tienda")
        #expect(Handoff.normalizedRemote("https://GitLab.com/vos/tienda") == "gitlab.com/vos/tienda")
        #expect(Handoff.normalizedRemote("ssh://git@gitlab.com:2222/vos/tienda.git/") == "gitlab.com/vos/tienda")
        #expect(Handoff.normalizedRemote("https://usuario@github.com/Vos/Tienda.git") == "github.com/Vos/Tienda")
        #expect(Handoff.normalizedRemote("/srv/git/tienda.git") == "/srv/git/tienda")
    }

    @Test("Carpetas: la de Claude por directorio, la de Grok y la ruta en la otra carpeta personal")
    func folders() {
        #expect(Handoff.claudeProjectFolder("/Users/vos/Herd/tienda") == "-Users-vos-Herd-tienda")
        #expect(Handoff.claudeProjectFolder("/Users/vos/Application Support/a.b_c") == "-Users-vos-Application-Support-a-b-c")
        #expect(Handoff.claudeProjectFolder("/Users/vos/Diseño") == "-Users-vos-Dise-o")
        #expect(Handoff.grokFolder("%2FUsers%2Foficina%2FHerd%2Ftienda", from: "/Users/oficina/Herd/tienda", to: "/Users/casa/Herd/tienda")
            == "%2FUsers%2Fcasa%2FHerd%2Ftienda")
        #expect(Handoff.grokFolder("otra-cosa", from: "/a", to: "/b") == "otra-cosa")
        #expect(Handoff.mapPath("/Users/oficina/Herd/tienda", fromHome: "/Users/oficina", toHome: "/Users/casa") == "/Users/casa/Herd/tienda")
        #expect(Handoff.mapPath("/Users/oficina", fromHome: "/Users/oficina", toHome: "/Users/casa") == "/Users/casa")
        #expect(Handoff.mapPath("/Users/oficinas/x", fromHome: "/Users/oficina", toHome: "/Users/casa") == "/Users/oficinas/x")
        #expect(Handoff.mapPath("/opt/tienda", fromHome: "/Users/oficina", toHome: "/Users/casa") == "/opt/tienda")
    }

    @Test("Comprimir y descomprimir cambia la carpeta en cwd, sin tocar otra que empieza igual")
    func packAndRewrite() throws {
        let dir = TempDir()
        let lines = (0..<20_000).map { #"{"n":\#($0),"cwd":"/a/tienda","x":"\#(String(repeating: "z", count: $0 % 50))"}"# }
            + [#"{"cwd":"/a/tienda/sub"}"#, #"{"cwd":"/a/tienda-2"}"#, #"{"cwd": "/a/tienda"}"#, #"{"otro":"/a/tienda"}"#]
        let source = dir.write("t.jsonl", lines.joined(separator: "\n") + "\n")
        let packed = dir.url.appendingPathComponent("p/t.lzfse")
        let size = try HandoffFiles.pack(source, to: packed)
        let original = Int64(try Data(contentsOf: source).count)
        #expect(size > 0 && size < original)
        let out = dir.url.appendingPathComponent("o/t.jsonl")
        try HandoffFiles.unpack(packed, to: out, replacements: HandoffFiles.directoryRewrite(from: "/a/tienda", to: "/b/casa"))
        let text = try String(contentsOf: out, encoding: .utf8)
        let result = text.split(separator: "\n").map(String.init)
        #expect(result.count == lines.count)
        #expect(result[0] == #"{"n":0,"cwd":"/b/casa","x":""}"#)
        #expect(result.suffix(4) == [#"{"cwd":"/b/casa/sub"}"#, #"{"cwd":"/a/tienda-2"}"#, #"{"cwd": "/b/casa"}"#, #"{"otro":"/a/tienda"}"#])
        // Sin reemplazos queda idéntico.
        try HandoffFiles.unpack(packed, to: out)
        let same = try Data(contentsOf: out) == Data(contentsOf: source)
        #expect(same)
    }

    // MARK: - Ida y vuelta

    /// En la oficina: el worktree «checkout» con un commit sin subir, un cambio y un archivo nuevo, y una
    /// sesión de Claude con su conversación (y un subagente) y su historial.
    struct OfficeSession {
        var project: Project
        var session: Session
        var worktree: String
        var conversation: String
    }

    func officeSession(_ world: HandoffWorld) -> OfficeSession {
        let office = world.office
        let repo = world.clone(on: office, "Herd/tienda")
        let worktree = office.path("Herd/tienda-checkout")
        runSh("git worktree add -q -b checkout \(shellQuote(worktree))", in: repo)
        writeText(worktree + "/README.md", "# Tienda\nPago\n")
        runSh("git commit -qam Pago", in: worktree)
        writeText(worktree + "/README.md", "# Tienda\nPago\nsin commitear\n")
        writeText(worktree + "/nuevo.txt", "archivo nuevo\n")
        writeText(worktree + "/.env", "SECRETO=1\n")
        let conversation = UUID().uuidString.lowercased()
        let transcript = office.claudeTranscript(conversation, directory: worktree)
        writeText(transcript.path, """
            {"type":"user","cwd":"\(worktree)","message":"hola"}
            {"type":"assistant","cwd":"\(worktree)/app"}
            {"type":"assistant","cwd":"\(worktree)-viejo"}

            """)
        writeText(transcript.deletingLastPathComponent().path + "/\(conversation)/subagents/agent-1.jsonl", #"{"cwd":"\#(worktree)"}"# + "\n")
        let session = Session(name: "Checkout", kind: .claude, agentSessionId: conversation)
        let history = HistoryStore(directory: office.history)
        history.append(HistoryEntry(date: Date(), role: .user, text: "hacé el checkout"), sessionId: session.id, agentName: "Claude Code")
        history.recordTranscript(sessionId: session.id, agent: .claude, conversationId: conversation, path: transcript.path)
        let branch = Branch(name: "checkout", mode: .worktree, worktreePath: worktree, sessions: [session])
        let project = Project(name: "tienda", path: repo, branches: [Branch(name: "main", mode: .main), branch])
        return OfficeSession(project: project, session: session, worktree: worktree, conversation: conversation)
    }

    func send(_ office: OfficeSession, from mac: TestMac, to root: URL) throws -> HandoffPackage {
        let branch = office.project.branches.first { $0.sessions.contains { $0.id == office.session.id } }!
        let result = try mac.exporter.export([.init(project: office.project, branch: branch, session: office.session)],
                                             machine: mac.machine, to: root)
        #expect(result.failures.isEmpty)
        return try #require(result.package)
    }

    @Test("Una sesión de Claude llega con su rama, sus cambios y su conversación, aunque cambie la carpeta personal")
    func claudeWorktreeTravels() throws {
        let world = HandoffWorld()
        let office = officeSession(world)
        let package = try send(office, from: world.office, to: world.root)
        let item = try #require(package.manifest.items.first)
        #expect(item.code?.branch == "checkout")
        #expect(item.code?.unpushedCommits == 1)
        #expect(item.code?.changedFiles == 2)
        #expect(item.code?.bundle != nil)
        #expect(item.carriesConversation)
        #expect(package.missingFiles().isEmpty)
        #expect(Handoff.packages(in: world.root).map(\.id) == [package.id])

        // En casa el proyecto no está: se clona en la misma ruta dentro de la carpeta personal.
        let house = world.house
        let repository = try house.importer.locate(item, from: world.office.machine, known: [])
        #expect(repository == .clone(url: world.remote, path: house.path("Herd/tienda")))
        let imported = try house.importer.importItem(item, from: package.url, placement: .init(repository: repository))
        let target = house.path("Herd/tienda-checkout")
        #expect(imported.directory == target)
        #expect(imported.branch.mode == .worktree && imported.branch.worktreePath == target)
        #expect(imported.notes.first?.contains("Cloné «tienda»") == true)
        #expect(readText(target + "/README.md") == "# Tienda\nPago\nsin commitear\n")
        #expect(readText(target + "/nuevo.txt") == "archivo nuevo\n")
        #expect(readText(target + "/.env") == nil)
        #expect(runSh("git log -1 --format=%s", in: target).output == "Pago")
        #expect(runSh("git status --porcelain", in: target).output == "M README.md\n?? nuevo.txt")
        #expect(runSh("git for-each-ref refs/havebee", in: target).output.isEmpty)

        let transcript = house.claudeTranscript(office.conversation, directory: target)
        let text = try #require(readText(transcript.path))
        #expect(text.contains(#""cwd":"\#(target)""#) && text.contains(#""cwd":"\#(target)/app""#))
        #expect(text.contains(#""cwd":"\#(office.worktree)-viejo""#))
        #expect(readText(transcript.deletingLastPathComponent().path + "/\(office.conversation)/subagents/agent-1.jsonl")
            == #"{"cwd":"\#(target)"}"# + "\n")
        #expect(house.agents.claudeTranscriptURL(office.conversation)?.path == transcript.path)
        let history = HistoryStore(directory: house.history)
        #expect(history.load(office.session.id).map(\.text) == ["hacé el checkout"])
        #expect(history.transcriptSegments(office.session.id).map(\.path) == [transcript.path])
    }

    @Test("De vuelta en la oficina, lo que ya viajó se reemplaza sin stash y lo nuevo de acá se guarda")
    func roundTrip() throws {
        let world = HandoffWorld()
        let office = officeSession(world)
        let first = try send(office, from: world.office, to: world.root)
        let firstItem = try #require(first.manifest.items.first)
        let house = world.house
        let imported = try house.importer.importItem(firstItem, from: first.url,
                                                    placement: .init(repository: try house.importer.locate(firstItem, from: world.office.machine, known: [])))
        try FileManager.default.removeItem(at: first.url)

        // En casa: un commit más y otro cambio.
        let target = imported.directory
        runSh("git commit -qam 'Pago listo' && git add nuevo.txt && git commit -qm 'Archivo nuevo'", in: target)
        writeText(target + "/README.md", "# Tienda\nPago\nsin commitear\ndesde casa\n")
        var session = office.session
        session.lastMessage = "listo"
        let houseProject = Project(name: "tienda", path: imported.projectPath,
                                   branches: [Branch(name: "checkout", mode: .worktree, worktreePath: target, sessions: [session])])
        let back = try house.exporter.export([.init(project: houseProject, branch: houseProject.branches[0], session: session)],
                                             machine: house.machine, to: world.root)
        let backItem = try #require(back.package?.manifest.items.first)
        #expect(backItem.code?.unpushedCommits == 3)

        // La oficina la recibe: su proyecto ya está y la carpeta sigue como cuando la mandó.
        let known = world.office.importer.knownProjects([office.project])
        let repository = try world.office.importer.locate(backItem, from: house.machine, known: known)
        #expect(repository == .known(projectId: office.project.id, path: office.project.path))
        let result = try world.office.importer.importItem(backItem, from: try #require(back.package).url, placement: .init(
            repository: repository, project: office.project, sentTree: firstItem.code?.tree))
        #expect(result.directory == office.worktree)
        #expect(result.notes.isEmpty)
        #expect(runSh("git log -1 --format=%s", in: office.worktree).output == "Archivo nuevo")
        #expect(readText(office.worktree + "/README.md") == "# Tienda\nPago\nsin commitear\ndesde casa\n")
        #expect(runSh("git stash list", in: office.worktree).output.isEmpty)
        #expect(readText(office.worktree + "/.env") == "SECRETO=1\n")
        let transcript = world.office.claudeTranscript(office.conversation, directory: office.worktree)
        #expect(readText(transcript.path)?.contains(#""cwd":"\#(office.worktree)""#) == true)
    }

    @Test("Si acá cambiaste algo después de mandarla, queda en un stash antes de traer lo del otro dispositivo")
    func localChangesGoToStash() throws {
        let world = HandoffWorld()
        let office = officeSession(world)
        let first = try send(office, from: world.office, to: world.root)
        let firstItem = try #require(first.manifest.items.first)
        writeText(office.worktree + "/README.md", "tocado después\n")
        let result = try world.office.importer.importItem(firstItem, from: first.url, placement: .init(
            repository: .known(projectId: office.project.id, path: office.project.path), project: office.project,
            sentTree: firstItem.code?.tree))
        #expect(result.notes.count == 1)
        #expect(runSh("git stash list", in: office.worktree).output.contains("antes de traer «Checkout»"))
        #expect(readText(office.worktree + "/README.md") == "# Tienda\nPago\nsin commitear\n")
    }

    @Test("Un worktree que iría a una carpeta oculta va donde Havebee pone los suyos", arguments: ["/.ssh/x", "/tienda/../../.config/git"])
    func worktreeInHiddenFolder(folder: String) throws {
        let world = HandoffWorld()
        let office = officeSession(world)
        let package = try send(office, from: world.office, to: world.root)
        var item = try #require(package.manifest.items.first)
        item.branch.worktreePath = (item.project.path as NSString).deletingLastPathComponent + folder
        let house = world.house
        let imported = try house.importer.importItem(item, from: package.url,
                                                     placement: .init(repository: .clone(url: world.remote, path: house.path("Herd/tienda"))))
        #expect(imported.directory.hasPrefix(house.path("Herd/tienda.worktrees/")), "\(imported.directory)")
        #expect(!FileManager.default.fileExists(atPath: house.path(".config/git")) && !FileManager.default.fileExists(atPath: house.path("Herd/.ssh")))
    }

    @Test("Una rama con commits de esta Mac que la otra no tiene no se pisa")
    func divergedBranch() throws {
        let world = HandoffWorld()
        let office = officeSession(world)
        let package = try send(office, from: world.office, to: world.root)
        let item = try #require(package.manifest.items.first)
        let repo = world.clone(on: world.house, "Herd/tienda")
        runSh("git branch checkout origin/main && git switch -q checkout && echo otra > otra.txt && git add -A && git commit -qm Otra && git switch -q main", in: repo)
        #expect(throws: HandoffError.self) {
            try world.house.importer.importItem(item, from: package.url, placement: .init(repository: .folder(repo)))
        }
        #expect(runSh("git log -1 --format=%s checkout", in: repo).output == "Otra")
    }

    @Test("En la carpeta principal: pasa a la rama de la sesión, salvo que haya algo corriendo ahí")
    func mainFolder() throws {
        let world = HandoffWorld()
        let office = world.office
        let repo = world.clone(on: office, "Herd/tienda")
        runSh("git switch -q -c pagos && echo uno > pagos.txt && git add -A && git commit -qm Pagos && echo dos >> pagos.txt", in: repo)
        let session = Session(name: "Pagos", kind: .shell, start: SessionStart(prompt: "Sin mandar"))
        let project = Project(name: "tienda", path: repo, branches: [Branch(name: "pagos", mode: .main, sessions: [session])])
        let result = try office.exporter.export([.init(project: project, branch: project.branches[0], session: session)],
                                                machine: office.machine, to: world.root)
        let package = try #require(result.package)
        let item = try #require(package.manifest.items.first)
        #expect(item.session.start == nil) // un pedido sin mandar no sale de esta computadora
        // Lo que restringe sí: si no, una segunda opinión podría editar en la otra.
        for (start, expected) in [
            (SessionStart(prompt: "Sin mandar", model: "opus", effort: "max", permissions: .readOnly, secondOpinionOf: UUID()),
             SessionStart(permissions: .readOnly, secondOpinionOf: SessionStart.unknownOriginal)),
            (SessionStart(prompt: "Sin mandar", permissions: .ask), SessionStart(permissions: .ask)),
        ] {
            var restricted = session
            restricted.start = start
            let folder = world.root.appendingPathComponent(UUID().uuidString)
            #expect(try office.exporter.item(.init(project: project, branch: project.branches[0], session: restricted), into: folder).session.start == expected)
        }

        let houseRepo = world.clone(on: world.house, "Proyectos/tienda")
        let housePlacement = HandoffImporter.Placement(repository: .folder(houseRepo), busyDirectories: [houseRepo])
        #expect(throws: HandoffError.self) { try world.house.importer.importItem(item, from: package.url, placement: housePlacement) }
        let imported = try world.house.importer.importItem(item, from: package.url, placement: .init(repository: .folder(houseRepo)))
        #expect(imported.directory == houseRepo)
        #expect(imported.mainHead == "pagos")
        #expect(imported.branch.mode == .main)
        #expect(runSh("git branch --show-current", in: houseRepo).output == "pagos")
        #expect(readText(houseRepo + "/pagos.txt") == "uno\ndos\n")
    }

    @Test("Codex: el rollout va al mismo lugar de ~/.codex con la carpeta nueva en su cwd")
    func codexRollout() throws {
        let world = HandoffWorld()
        let office = world.office
        let repo = world.clone(on: office, "Herd/tienda")
        let thread = "019a2b3c-4d5e-7f00-8a1b-2c3d4e5f6a7b"
        let relative = "sessions/2026/11/16/rollout-2026-11-16T10-00-00-\(thread).jsonl"
        writeText(office.agents.codexHome.appendingPathComponent(relative).path,
              #"{"type":"session_meta","payload":{"id":"\#(thread)","cwd":"\#(repo)","source":"cli"}}"# + "\n")
        let session = Session(name: "Codex", kind: .codex, agentSessionId: thread)
        let project = Project(name: "tienda", path: repo, branches: [Branch(name: "main", mode: .main, sessions: [session])])
        let result = try office.exporter.export([.init(project: project, branch: project.branches[0], session: session)],
                                                machine: office.machine, to: world.root)
        let package = try #require(result.package)
        let item = try #require(package.manifest.items.first)
        #expect(item.code?.bundle == nil)
        let houseRepo = world.clone(on: world.house, "Herd/tienda")
        _ = try world.house.importer.importItem(item, from: package.url, placement: .init(repository: .folder(houseRepo)))
        let rollout = try #require(world.house.agents.codexRolloutURL(thread))
        #expect(rollout.path.hasSuffix(relative))
        #expect(world.house.agents.isCodexConversation(thread, in: houseRepo))
    }

    @Test("Un paquete a medias no está listo, y uno nuevo de las mismas sesiones reemplaza al anterior")
    func readinessAndSupersede() throws {
        let world = HandoffWorld()
        let office = officeSession(world)
        let first = try send(office, from: world.office, to: world.root)
        let second = try send(office, from: world.office, to: world.root)
        #expect(Handoff.packages(in: world.root).map(\.id) == [second.id])
        #expect(!FileManager.default.fileExists(atPath: first.url.path))
        let item = try #require(second.manifest.items.first)
        let bundle = second.url.appendingPathComponent(item.session.id.uuidString).appendingPathComponent("code.bundle")
        let handle = try FileHandle(forWritingTo: bundle)
        try handle.truncate(atOffset: 10)
        try handle.close()
        #expect(second.missingFiles() == ["code.bundle"])
    }

    @Test("Si ya hay otra cosa en la carpeta donde iría el proyecto, no se toca")
    func folderTaken() throws {
        let world = HandoffWorld()
        let office = officeSession(world)
        let package = try send(office, from: world.office, to: world.root)
        let item = try #require(package.manifest.items.first)
        writeText(world.house.path("Herd/tienda/notas.txt"), "otra cosa\n")
        #expect(throws: HandoffError.self) { try world.house.importer.locate(item, from: world.office.machine, known: []) }
    }
}
