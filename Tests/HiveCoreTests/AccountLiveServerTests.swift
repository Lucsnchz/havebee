import Foundation
import Testing
@testable import HiveCore

/// La app contra el servidor de verdad (`havebee-api`). Solo corre con
/// `HAVEBEE_API_URL=http://127.0.0.1:8765 HAVEBEE_API_LOG=<storage/logs/laravel.log>`: el servidor manda
/// los mails al registro y de ahí se leen los códigos.
@Suite("Cuenta: contra el servidor de verdad", .enabled(if: ProcessInfo.processInfo.environment["HAVEBEE_API_URL"] != nil))
struct AccountLiveServerTests {
    let server = URL(string: ProcessInfo.processInfo.environment["HAVEBEE_API_URL"] ?? "http://127.0.0.1")!
    let log = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HAVEBEE_API_LOG"] ?? "/dev/null")
    let email = "prueba-\(UUID().uuidString.prefix(8).lowercased())@example.com"

    /// El último código que el servidor «mandó» a ese mail.
    func mailedCode(intro: String) throws -> String {
        let text = try String(contentsOf: log, encoding: .utf8)
        let pattern = try Regex("\(intro)\\s+([0-9]{6})")
        return try #require(text.matches(of: pattern).last.map { String($0.output[1].substring!) })
    }

    func signIn() async throws -> (AccountAPI, AccountLogin) {
        let api = AccountAPI(server: server)
        let request = try await api.requestCode(email: email)
        let login = try await api.verify(email: email, code: try mailedCode(intro: "Tu código para entrar a Havebee es:"), request: request)
        return (AccountAPI(server: server, token: login.token), login)
    }

    @Test("Crear la cuenta, sumar otra computadora, recuperar con el kit y borrar todo")
    func wholeAccount() async throws {
        let (first, firstLogin) = try await signIn()
        let created = try await AccountFlows.createKey(api: first, accountId: firstLogin.accountId)
        try await AccountFlows.setName("Mac de la oficina", api: first, deviceId: firstLogin.deviceId, key: created.key)
        #expect(try await first.account().approved)

        // La segunda, aprobada con el código.
        let (second, secondLogin) = try await signIn()
        #expect(secondLogin.hasKey)
        await #expect(throws: AccountAPIError.server(status: 403, code: "device_not_approved")) { try await second.devices() }
        let pending = try await AccountFlows.startPairing(api: second, accountId: secondLogin.accountId)
        #expect(try await AccountFlows.finishPairing(api: second, pending: pending) == nil)
        let invite = try #require(try await first.pairingInvites().first { $0.id == pending.request.id })
        await #expect(throws: VaultError.wrongCode) {
            try await AccountFlows.approve(api: first, invite: invite, code: DevicePairing.start(accountId: firstLogin.accountId).code,
                                           accountId: firstLogin.accountId, key: created.key)
        }
        try await AccountFlows.approve(api: first, invite: invite, code: pending.code, accountId: firstLogin.accountId, key: created.key)
        #expect(try await AccountFlows.finishPairing(api: second, pending: pending) == created.key)

        // La tercera, con el kit.
        let (third, thirdLogin) = try await signIn()
        #expect(try await AccountFlows.recover(api: third, accountId: thirdLogin.accountId, code: created.recoveryCode) == created.key)

        let devices = try await second.devices()
        #expect(devices.count == 3)
        let named = try #require(devices.first { $0.id == firstLogin.deviceId }?.label)
        #expect(try DeviceLabel.open(named, device: firstLogin.deviceId, key: created.key) == "Mac de la oficina")

        // Sacar la tercera le corta el acceso.
        try await first.removeDevice(thirdLogin.deviceId)
        await #expect(throws: AccountAPIError.signedOut) { try await third.account() }
        // Y aunque guarde la clave, entrar con el mail no la aprueba: hace falta otra computadora o el kit.
        let (again, againLogin) = try await signIn()
        await #expect(throws: AccountAPIError.server(status: 403, code: "device_not_approved")) { try await again.devices() }
        await #expect(throws: VaultError.wrongCode) {
            try await AccountFlows.recover(api: again, accountId: againLogin.accountId, code: RecoveryKit.generate().code)
        }
        #expect(try await again.account().approved == false)

        // Objetos: uno grande, agregar al final, conflicto, marca de borrado y paquete que se borra.
        let ledgers = FileManager.default.temporaryDirectory.appendingPathComponent("havebee-live-\(UUID().uuidString)")
        let office = ObjectSync(api: first, key: created.key, accountId: firstLogin.accountId, file: ledgers.appendingPathComponent("a.json"))
        let house = ObjectSync(api: second, key: created.key, accountId: firstLogin.accountId, file: ledgers.appendingPathComponent("b.json"))
        let big = Vault.random(9 << 20)
        #expect(try await office.replace(.conversation, "c1", content: big, bulk: true).parts == 3)
        try await office.append(.history, "s1", data: Data("hola\n".utf8)) { Data("hola\n".utf8) }
        try await office.append(.history, "s1", data: Data("chau\n".utf8)) { Data("hola\nchau\n".utf8) }
        let (changes, problems) = try await house.pull()
        #expect(problems.isEmpty && Set(changes.map(\.ref)) == ["c1", "s1"])
        final class Box: @unchecked Sendable { var content: ObjectSync.Content? }
        let box = Box()
        try await house.fetch(.conversation, "c1") { box.content = $0 }
        #expect(box.content == .whole(big))
        try await house.fetch(.history, "s1") { box.content = $0 }
        #expect(box.content == .whole(Data("hola\nchau\n".utf8)))
        try await office.replace(.project, "p1", content: Data("v1".utf8))
        _ = try await house.pull()
        try await office.replace(.project, "p1", content: Data("v2".utf8))
        await #expect(throws: AccountAPIError.conflict(version: 2)) { try await house.replace(.project, "p1", content: Data("x".utf8)) }
        try await office.delete(.project, "p1")
        try await office.replace(.transfer, "t1", content: Data("paquete".utf8), bulk: true)
        try await office.destroy(.transfer, "t1")
        let later = try await house.pull()
        // El paquete se creó y se borró entre dos lecturas: para la otra nunca existió.
        #expect(later.problems.isEmpty && later.changes.map(\.ref) == ["p1"] && later.changes.allSatisfy { $0.isDeleted })

        // Borrar la cuenta, con el código del mail: siempre a las 72 horas, y se cancela.
        try await first.requestDeleteCode()
        #expect(try await first.deleteAccount(code: try mailedCode(intro: "Tu código para borrar tu cuenta de Havebee es:")) != nil)
        #expect(try await second.account().deletionDueAt != nil)
        try await first.cancelDeletion()
        #expect(try await second.account().deletionDueAt == nil)
    }
}
