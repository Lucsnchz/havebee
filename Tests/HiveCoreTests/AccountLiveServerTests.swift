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
        try await api.requestCode(email: email)
        let login = try await api.verify(email: email, code: try mailedCode(intro: "Tu código para entrar a Havebee es:"))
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

        // Borrar la cuenta, con el código del mail.
        try await first.requestDeleteCode()
        #expect(try await first.deleteAccount(code: try mailedCode(intro: "Tu código para borrar tu cuenta de Havebee es:")) == nil)
        await #expect(throws: AccountAPIError.signedOut) { try await second.account() }
    }
}
