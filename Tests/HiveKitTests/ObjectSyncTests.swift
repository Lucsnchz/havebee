import Foundation
import Testing
@testable import HiveCore

/// El motor de sincronización: dos computadoras de la misma cuenta contra el servidor falso, también
/// cuando el servidor hace trampa.
@Suite("Sincronización: el motor")
struct ObjectSyncTests {
    let server = FakeAccountServer()
    let email = "ana@example.com"
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("havebee-sync-\(UUID().uuidString)")

    struct Computer {
        let api: AccountAPI
        let sync: ObjectSync
        let ledger: URL
    }

    /// La cuenta con dos computadoras aprobadas, cada una con su registro en disco.
    func twoComputers() async throws -> (office: Computer, house: Computer, key: AccountKey, accountId: UUID) {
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
        func computer(_ api: AccountAPI, _ name: String) -> Computer {
            let ledger = folder.appendingPathComponent("\(name)/ledger.json")
            return Computer(api: api, sync: ObjectSync(api: api, key: created.key, accountId: officeLogin.accountId, file: ledger), ledger: ledger)
        }
        return (computer(officeAPI, "oficina"), computer(houseAPI, "casa"), created.key, officeLogin.accountId)
    }

    /// Lo que baja una computadora de un objeto.
    func fetched(_ sync: ObjectSync, _ kind: SyncKind, _ ref: String) async throws -> ObjectSync.Content {
        let box = Box()
        try await sync.fetch(kind, ref) { box.content = $0 }
        return try #require(box.content)
    }

    final class Box: @unchecked Sendable { var content: ObjectSync.Content? }

    /// Bytes al azar: no se comprimen, así cada 4 MB es una parte.
    static func noise(_ count: Int) -> Data { Vault.random(count) }

    @Test("Los ids salen de la clave: iguales en todas las computadoras, distintos por tipo, id y cuenta")
    func ids() throws {
        let key = try #require(AccountKey(bytes: Data(0..<32)))
        // Calculados aparte, con HKDF y HMAC de Python (docs/protocolo-cuenta.md, sección 9.6).
        #expect(ObjectID.derive(.project, "6f2c1b0e-8d4a-4c2e-9b1f-3a5d7e9c0b12", key: key).uuidString.lowercased()
                == "5aacc17a-8088-6308-bb90-d285514ebc7d")
        #expect(ObjectID.derive(.settings, "settings", key: key).uuidString.lowercased() == "6292bc9f-8c78-f614-9e06-36b7026c48d9")
        let other = AccountKey.generate()
        #expect(ObjectID.derive(.history, "a", key: key) != ObjectID.derive(.conversation, "a", key: key))
        #expect(ObjectID.derive(.history, "a", key: key) != ObjectID.derive(.history, "b", key: key))
        #expect(ObjectID.derive(.history, "a", key: key) != ObjectID.derive(.history, "a", key: other))
        // El tipo y el id van con su largo: "ab"+"c" no es "a"+"bc".
        #expect(ObjectID.derive(.history, "ab", key: key) != ObjectID.derive(.history, "a", key: key))
    }

    @Test("Una escribe entero y la otra lo baja; lo que escribió una no le vuelve como cambio")
    func replaces() async throws {
        let (office, house, _, _) = try await twoComputers()
        let settings = Data(#"{"tema":"oscuro"}"#.utf8)
        try await office.sync.replace(.settings, "settings", content: settings, meta: ["formato": "1"])
        #expect(try await office.sync.pull().changes.isEmpty)

        let (changes, problems) = try await house.sync.pull()
        #expect(problems.isEmpty && changes.count == 1)
        let change = try #require(changes.first)
        #expect(change.kind == .settings && change.ref == "settings" && !change.isDeleted && change.head?.meta["formato"] == "1")
        #expect(try await fetched(house.sync, .settings, "settings") == .whole(settings))
        #expect(try await fetched(house.sync, .settings, "settings") == .unchanged)
        #expect(server.headReads == 0)
    }

    @Test("Lo que crece por el final: se sube y se baja solo lo nuevo; un reemplazo vuelve a bajar todo")
    func appends() async throws {
        let (office, house, _, _) = try await twoComputers()
        let first = Data("hola\n".utf8)
        let more = Data("¿seguimos?\n".utf8)
        try await office.sync.append(.history, "s1", data: first) { first }
        _ = try await house.sync.pull()
        #expect(try await fetched(house.sync, .history, "s1") == .whole(first))

        let head = try await office.sync.append(.history, "s1", data: more) { first + more }
        #expect(head.parts == 2 && head.generation == 1)
        _ = try await house.sync.pull()
        let reads = server.partReads
        #expect(try await fetched(house.sync, .history, "s1") == .appended(more))
        #expect(server.partReads == reads + 1)

        try await office.sync.replace(.history, "s1", content: Data("de nuevo\n".utf8))
        _ = try await house.sync.pull()
        #expect(try await fetched(house.sync, .history, "s1") == .whole(Data("de nuevo\n".utf8)))
    }

    @Test("Un archivo grande va en partes de 4 MB y llega entero")
    func big() async throws {
        let (office, house, _, _) = try await twoComputers()
        let content = Self.noise(9 << 20)
        let head = try await office.sync.replace(.conversation, "c1", content: content, bulk: true)
        #expect(head.parts == 3)
        #expect(server.stored(try #require(await office.sync.entry(.conversation, "c1")).seen.flatMap { UUID(uuidString: $0.object) }!)?.bulk == true)
        _ = try await house.sync.pull()
        #expect(try await fetched(house.sync, .conversation, "c1") == .whole(content))
    }

    @Test("Si otra escribió antes, falla con conflicto; después de leer, se puede")
    func conflicts() async throws {
        let (office, house, _, _) = try await twoComputers()
        try await office.sync.replace(.project, "p1", content: Data("v1".utf8))
        _ = try await house.sync.pull()
        try await office.sync.replace(.project, "p1", content: Data("v2 de la oficina".utf8))

        await #expect(throws: AccountAPIError.conflict(version: 2)) {
            try await house.sync.replace(.project, "p1", content: Data("v2 de casa".utf8))
        }
        _ = try await house.sync.pull()
        try await house.sync.replace(.project, "p1", content: Data("v3 de casa".utf8))
        _ = try await office.sync.pull()
        #expect(try await fetched(office.sync, .project, "p1") == .whole(Data("v3 de casa".utf8)))
    }

    @Test("Un servidor que devuelve una versión vieja, mueve un head o cambia el tipo: se detecta y no se usa")
    func rejectsTampering() async throws {
        let (office, house, key, _) = try await twoComputers()
        try await office.sync.replace(.project, "p1", content: Data("v1".utf8))
        let id = await office.sync.id(.project, "p1")
        let oldHead = try #require(server.stored(id)?.head)
        try await office.sync.replace(.project, "p1", content: Data("v2".utf8))
        _ = try await house.sync.pull()
        let seen = await house.sync.entry(.project, "p1")?.seen

        // Vuelta atrás.
        server.tamper(id) { $0.head = oldHead }
        var result = try await house.sync.pull()
        #expect(result.changes.isEmpty && result.problems == [SyncProblem(id: id, error: .rollback)])
        #expect(await house.sync.entry(.project, "p1")?.seen == seen)

        // El head de otro objeto.
        try await office.sync.replace(.project, "p2", content: Data("otro".utf8))
        let otherHead = try #require(server.stored(await office.sync.id(.project, "p2"))?.head)
        server.tamper(id) { $0.head = otherHead }
        result = try await house.sync.pull()
        #expect(result.problems.map(\.id).contains(id))

        // Un head válido pero que dice ser otra cosa (solo con la clave se puede armar).
        let fake = try ObjectVault.replace(Data(), object: id, after: seen, meta: ["kind": "settings", "ref": "settings"], key: key)
        server.tamper(id) { $0.head = fake.head }
        result = try await house.sync.pull()
        #expect(result.problems == [SyncProblem(id: id, error: .tampered)])
    }

    @Test("Si faltan partes o vienen cambiadas de lugar, el contenido no se acepta")
    func rejectsBadParts() async throws {
        let (office, house, _, _) = try await twoComputers()
        let content = Self.noise(9 << 20)
        try await office.sync.replace(.conversation, "c1", content: content)
        let id = await office.sync.id(.conversation, "c1")
        _ = try await house.sync.pull()

        // Como el servidor cambió la versión, la primera vez parece una carrera; después de volver a
        // leer, sigue mal: es trampa.
        server.tamper(id) { $0.parts.swapAt(0, 1) }
        await #expect(throws: SyncError.stale(id)) { try await house.sync.fetch(.conversation, "c1") { _ in } }
        #expect(try await house.sync.pull().changes.isEmpty)
        await #expect(throws: SyncError.tampered(id)) { try await house.sync.fetch(.conversation, "c1") { _ in } }

        server.tamper(id) { $0.parts.swapAt(0, 1); $0.parts.removeLast() }
        _ = try await house.sync.pull()
        await #expect(throws: SyncError.tampered(id)) { try await house.sync.fetch(.conversation, "c1") { _ in } }
    }

    @Test("Si la otra lo reemplaza mientras esta lo baja, se vuelve a leer y llega lo nuevo")
    func race() async throws {
        let (office, house, _, _) = try await twoComputers()
        try await office.sync.replace(.conversation, "c1", content: Self.noise(5 << 20))
        _ = try await house.sync.pull()
        let newer = Self.noise(6 << 20)
        try await office.sync.replace(.conversation, "c1", content: newer)
        await #expect(throws: SyncError.stale(await office.sync.id(.conversation, "c1"))) {
            try await house.sync.fetch(.conversation, "c1") { _ in }
        }
        _ = try await house.sync.pull()
        #expect(try await fetched(house.sync, .conversation, "c1") == .whole(newer))
    }

    @Test("Borrar deja una marca: la otra se entera, y si se vuelve a crear el reloj sigue")
    func deletes() async throws {
        let (office, house, _, _) = try await twoComputers()
        try await office.sync.replace(.project, "p1", content: Data("v1".utf8))
        _ = try await house.sync.pull()
        try await office.sync.delete(.project, "p1")

        var changes = try await house.sync.pull().changes
        #expect(changes.count == 1 && changes[0].isDeleted && changes[0].head != nil)
        #expect(await house.sync.known(.project).isEmpty)
        #expect(server.stored(await office.sync.id(.project, "p1"))?.parts.isEmpty == true)

        try await office.sync.replace(.project, "p1", content: Data("volvió".utf8))
        let result = try await house.sync.pull()
        changes = result.changes
        #expect(result.problems.isEmpty && changes.count == 1 && !changes[0].isDeleted)
        #expect(await house.sync.known(.project).map(\.ref) == ["p1"])
    }

    @Test("Los paquetes de traspaso se borran del servidor del todo")
    func destroys() async throws {
        let (office, house, _, _) = try await twoComputers()
        try await office.sync.replace(.transfer, "t1", content: Data("paquete".utf8), bulk: true)
        _ = try await house.sync.pull()
        try await office.sync.destroy(.transfer, "t1")
        let changes = try await house.sync.pull().changes
        #expect(changes == [SyncChange(kind: .transfer, ref: "t1", id: await office.sync.id(.transfer, "t1"), head: nil)])
        #expect(server.objectCount() == 0)
    }

    @Test("Con muchas partes chicas se vuelve a subir todo junto, y la otra lo baja entero")
    func compacts() async throws {
        let (office, house, _, _) = try await twoComputers()
        var all = Data()
        for index in 0..<70 {
            let line = Data("línea \(index)\n".utf8)
            all += line
            let whole = all
            try await office.sync.append(.history, "s1", data: line) { whole }
            if index == 10 {
                _ = try await house.sync.pull()
                try await house.sync.fetch(.history, "s1") { _ in }
            }
        }
        let head = try #require(await office.sync.entry(.history, "s1")?.seen)
        #expect(head.generation == 2 && head.parts < 10)
        _ = try await house.sync.pull()
        #expect(try await fetched(house.sync, .history, "s1") == .whole(all))
    }

    @Test("Lo que recuerda queda en disco: sigue donde quedó y sigue rechazando versiones viejas")
    func persists() async throws {
        let (office, house, key, accountId) = try await twoComputers()
        try await office.sync.replace(.project, "p1", content: Data("v1".utf8))
        let id = await office.sync.id(.project, "p1")
        let oldHead = try #require(server.stored(id)?.head)
        try await office.sync.replace(.project, "p1", content: Data("v2".utf8))
        _ = try await house.sync.pull()

        let reopened = ObjectSync(api: house.api, key: key, accountId: accountId, file: house.ledger)
        #expect(try await reopened.pull().changes.isEmpty)
        server.tamper(id) { $0.head = oldHead }
        #expect(try await reopened.pull().problems.map(\.error) == [.rollback])
        let attributes = try FileManager.default.attributesOfItem(atPath: house.ledger.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        // Otra cuenta en la misma computadora empieza de cero.
        let fresh = ObjectSync(api: house.api, key: key, accountId: UUID(), file: house.ledger)
        let ledger = await fresh.ledger
        #expect(ledger.cursor == 0 && ledger.entries.isEmpty)
    }

    @Test("Con la cuenta llena, el servidor rechaza la subida")
    func full() async throws {
        let (office, _, _, _) = try await twoComputers()
        server.quotaBytes = 1 << 20
        await #expect(throws: AccountAPIError.server(status: 507, code: "quota_exceeded")) {
            try await office.sync.replace(.conversation, "c1", content: Self.noise(2 << 20), bulk: true)
        }
        #expect(await office.sync.entry(.conversation, "c1") == nil)
    }

    @Test("Algo mucho más grande que lo de su tipo no se sube, y si otra lo subió no se empieza a bajar")
    func tooBig() async throws {
        let (office, house, key, _) = try await twoComputers()
        await #expect(throws: SyncError.tooBig) { try await office.sync.replace(.lease, "x", content: Self.noise(65 << 10)) }

        // Como lo haría una computadora que no respeta el tope.
        let id = ObjectID.derive(.lease, "x", key: key)
        let write = try ObjectVault.replace(Self.noise(65 << 10), object: id, after: nil, meta: ["kind": "lease", "ref": "x"], key: key)
        let upload = try await office.api.createUpload(bulk: false)
        for (index, part) in write.parts.enumerated() { try await office.api.putPart(upload: upload, index: index, data: part) }
        _ = try await office.api.commit(id, append: false, expectedVersion: 0, head: write.head, upload: upload)
        #expect(try await house.sync.pull().changes.count == 1)
        let reads = server.partReads
        await #expect(throws: SyncError.tampered(id)) { try await house.sync.fetch(.lease, "x") { _ in } }
        #expect(server.partReads == reads)
        #expect(await house.sync.rejectedCount == 1)
    }

    @Test("Lo que llega cambiado o viejo queda contado, también al volver a abrir, hasta que llegue algo que sí pasa")
    func countsRejected() async throws {
        let (office, house, key, accountId) = try await twoComputers()
        try await office.sync.replace(.settings, "settings", content: Data("uno".utf8))
        let id = await office.sync.id(.settings, "settings")
        let old = try #require(server.stored(id))
        _ = try await house.sync.pull()
        #expect(try await fetched(house.sync, .settings, "settings") == .whole(Data("uno".utf8)))
        try await office.sync.replace(.settings, "settings", content: Data("dos".utf8))
        let new = try #require(server.stored(id))
        _ = try await house.sync.pull()
        #expect(await house.sync.rejectedCount == 0)

        // El servidor devuelve la versión de antes.
        server.tamper(id) { $0.head = old.head; $0.parts = old.parts }
        #expect(try await house.sync.pull().problems.map(\.error) == [.rollback])
        #expect(await house.sync.rejectedCount == 1)
        let reopened = ObjectSync(api: house.api, key: key, accountId: accountId, file: house.ledger)
        #expect(await reopened.rejectedCount == 1)

        server.tamper(id) { $0.head = new.head; $0.parts = new.parts }
        _ = try await reopened.pull()
        #expect(try await fetched(reopened, .settings, "settings") == .whole(Data("dos".utf8)))
        #expect(await reopened.rejectedCount == 0)
    }
}
