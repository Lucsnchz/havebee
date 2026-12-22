import Foundation
import Testing
@testable import HiveCore

/// Archivos que crecen (historial y conversaciones): dos computadoras contra el servidor falso.
@Suite("Sincronización: archivos que crecen")
struct FileSyncTests {
    let server = FakeAccountServer()
    let email = "ana@example.com"
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("havebee-files-\(UUID().uuidString)")

    struct Computer {
        let objects: ObjectSync
        let files: FileSync
        let dir: URL
    }

    func twoComputers() async throws -> (office: Computer, house: Computer) {
        let base = AccountAPI(server: URL(string: "https://api.test")!, transport: server)
        func login() async throws -> (AccountAPI, AccountLogin) {
            let request = try await base.requestCode(email: email)
            let login = try await base.verify(email: email, code: try #require(server.code(for: email)), request: request)
            return (AccountAPI(server: base.server, token: login.token, transport: server), login)
        }
        let (officeAPI, officeLogin) = try await login()
        let created = try await AccountFlows.createKey(api: officeAPI, accountId: officeLogin.accountId)
        let (houseAPI, houseLogin) = try await login()
        _ = try await AccountFlows.recover(api: houseAPI, accountId: houseLogin.accountId, code: created.recoveryCode)
        func computer(_ api: AccountAPI, _ name: String) throws -> Computer {
            let dir = folder.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let objects = ObjectSync(api: api, key: created.key, accountId: officeLogin.accountId, file: dir.appendingPathComponent("objects.json"))
            return Computer(objects: objects, files: FileSync(objects: objects, accountId: officeLogin.accountId,
                                                              file: dir.appendingPathComponent("files.json")), dir: dir)
        }
        return (try computer(officeAPI, "oficina"), try computer(houseAPI, "casa"))
    }

    func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        // La fecha tiene que cambiar aunque el test corra en el mismo segundo.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double.random(in: 1...1000))],
                                              ofItemAtPath: url.path)
    }

    @Test("La primera vez sube entero, después solo lo nuevo; la otra baja lo nuevo y queda igual")
    func grows() async throws {
        let (office, house) = try await twoComputers()
        let source = office.dir.appendingPathComponent("s.jsonl")
        try "uno\ndos\n".write(to: source, atomically: true, encoding: .utf8)
        let file = SyncedFile(kind: .history, ref: "s/jsonl", url: source, meta: ["session": "s"])
        #expect(try await office.files.upload(file) == 8)
        #expect(try await office.files.upload(file) == 0)

        let target = house.dir.appendingPathComponent("s.jsonl")
        _ = try await house.objects.pull()
        #expect(try await house.files.download(.history, "s/jsonl", to: target))
        #expect(try String(contentsOf: target, encoding: .utf8) == "uno\ndos\n")

        try append("tres\n", to: source)
        #expect(try await office.files.upload(file) == 5)
        let reads = server.partReads
        _ = try await house.objects.pull()
        #expect(try await house.files.download(.history, "s/jsonl", to: target))
        #expect(try String(contentsOf: target, encoding: .utf8) == "uno\ndos\ntres\n")
        #expect(server.partReads == reads + 1)
        // Sin cambios nuevos no baja nada.
        _ = try await house.objects.pull()
        #expect(try await house.files.download(.history, "s/jsonl", to: target) == false)
    }

    @Test("Si cambió por dentro, sube entero como generación nueva y la otra lo baja entero")
    func rewrites() async throws {
        let (office, house) = try await twoComputers()
        let source = office.dir.appendingPathComponent("rollout.jsonl")
        try "a\nb\nc\n".write(to: source, atomically: true, encoding: .utf8)
        let file = SyncedFile(kind: .conversation, ref: "codex/sessions/rollout.jsonl", url: source, bulk: true)
        try await office.files.upload(file)
        let target = house.dir.appendingPathComponent("rollout.jsonl")
        _ = try await house.objects.pull()
        try await house.files.download(.conversation, "codex/sessions/rollout.jsonl", to: target)

        try "x\ny\nc\nd\n".write(to: source, atomically: true, encoding: .utf8)
        #expect(try await office.files.upload(file) == 8)
        _ = try await house.objects.pull()
        try await house.files.download(.conversation, "codex/sessions/rollout.jsonl", to: target)
        #expect(try String(contentsOf: target, encoding: .utf8) == "x\ny\nc\nd\n")
    }

    @Test("Si el archivo de acá ya no es el que se bajó, se baja entero")
    func repairsLocal() async throws {
        let (office, house) = try await twoComputers()
        let source = office.dir.appendingPathComponent("s.md")
        try "# Sesión\n".write(to: source, atomically: true, encoding: .utf8)
        let file = SyncedFile(kind: .history, ref: "s/md", url: source)
        try await office.files.upload(file)
        let target = house.dir.appendingPathComponent("s.md")
        _ = try await house.objects.pull()
        try await house.files.download(.history, "s/md", to: target)

        try append("- hola\n", to: source)
        try await office.files.upload(file)
        try "roto".write(to: target, atomically: true, encoding: .utf8)
        _ = try await house.objects.pull()
        try await house.files.download(.history, "s/md", to: target)
        #expect(try String(contentsOf: target, encoding: .utf8) == "# Sesión\n- hola\n")
    }

    @Test("Lo que se borró de la cuenta (la regla de los 14 días) vuelve a subir entero si se usa otra vez")
    func reuploadsAfterDelete() async throws {
        let (office, _) = try await twoComputers()
        let source = office.dir.appendingPathComponent("t.jsonl")
        try "uno\n".write(to: source, atomically: true, encoding: .utf8)
        let file = SyncedFile(kind: .conversation, ref: "claude/t.jsonl", url: source, meta: ["session": "s"], bulk: true)
        try await office.files.upload(file)
        try await office.files.delete(.conversation, "claude/t.jsonl")
        #expect(server.objectCount(email: email) == 1)
        try append("dos\n", to: source)
        #expect(try await office.files.upload(file) == 8)
        #expect(await office.objects.known(.conversation).count == 1)
    }

    @Test("Muchas subidas chicas: al pasar de 64 partes se vuelve a subir entero")
    func compacts() async throws {
        let (office, house) = try await twoComputers()
        let source = office.dir.appendingPathComponent("long.jsonl")
        try "0\n".write(to: source, atomically: true, encoding: .utf8)
        let file = SyncedFile(kind: .history, ref: "long/jsonl", url: source)
        try await office.files.upload(file)
        var expected = "0\n"
        for index in 1...70 {
            try append("\(index)\n", to: source)
            expected += "\(index)\n"
            try await office.files.upload(file)
        }
        let head = try #require(await office.objects.entry(.history, "long/jsonl")?.seen)
        #expect(head.parts <= 64)
        let target = house.dir.appendingPathComponent("long.jsonl")
        _ = try await house.objects.pull()
        try await house.files.download(.history, "long/jsonl", to: target)
        #expect(try String(contentsOf: target, encoding: .utf8) == expected)
    }
}
