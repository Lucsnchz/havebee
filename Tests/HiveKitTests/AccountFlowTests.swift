import Foundation
import Testing
@testable import HiveCore

/// Dos computadoras contra el servidor falso: crear la cuenta, sumar otra con el código o con el kit.
@Suite("Cuenta: crear, sumar computadoras y recuperar")
struct AccountFlowTests {
    let server = FakeAccountServer()
    let email = "ana@example.com"

    func signIn() async throws -> (AccountAPI, AccountLogin) {
        let api = AccountAPI(server: URL(string: "https://api.test")!, transport: server)
        let request = try await api.requestCode(email: email)
        let login = try await api.verify(email: email, code: try #require(server.code(for: email)), request: request)
        return (AccountAPI(server: api.server, token: login.token, transport: server), login)
    }

    @Test("La primera computadora crea la clave y queda aprobada; el kit no se guarda en el servidor sin cifrar")
    func firstDevice() async throws {
        let (api, login) = try await signIn()
        #expect(!login.hasKey)
        let created = try await AccountFlows.createKey(api: api, accountId: login.accountId)
        let info = try await api.account()
        #expect(info.hasKey && info.approved && info.email == email)
        let secret = try #require(RecoveryKit.secret(from: created.recoveryCode))
        let wrap = try await api.recover(proof: RecoveryKit.proof(secret: secret, accountId: login.accountId))
        #expect(!wrap.contains(created.key.bytes))
        #expect(try RecoveryKit.unwrap(wrap, code: created.recoveryCode, accountId: login.accountId) == created.key)
    }

    @Test("Otra computadora: pide, la primera aprueba con el código y las dos tienen la misma clave")
    func pairs() async throws {
        let (first, firstLogin) = try await signIn()
        let key = try await AccountFlows.createKey(api: first, accountId: firstLogin.accountId).key
        let (second, secondLogin) = try await signIn()
        #expect(secondLogin.hasKey && secondLogin.accountId == firstLogin.accountId)

        let pending = try await AccountFlows.startPairing(api: second, accountId: secondLogin.accountId)
        #expect(try await AccountFlows.finishPairing(api: second, pending: pending) == nil)
        await #expect(throws: AccountAPIError.server(status: 403, code: "device_not_approved")) { try await second.devices() }

        let invite = try #require(try await first.pairingInvites().first)
        try await AccountFlows.approve(api: first, invite: invite, code: pending.code, accountId: firstLogin.accountId, key: key)
        #expect(try await AccountFlows.finishPairing(api: second, pending: pending) == key)
        #expect(try await second.account().approved)
        #expect(try await second.devices().count == 2)
        #expect(server.pairingCount() == 0)
    }

    @Test("Con un código equivocado no se aprueba nada")
    func wrongCode() async throws {
        let (first, firstLogin) = try await signIn()
        let key = try await AccountFlows.createKey(api: first, accountId: firstLogin.accountId).key
        let (second, secondLogin) = try await signIn()
        _ = try await AccountFlows.startPairing(api: second, accountId: secondLogin.accountId)
        let invite = try #require(try await first.pairingInvites().first)

        await #expect(throws: VaultError.wrongCode) {
            try await AccountFlows.approve(api: first, invite: invite, code: "AAAA-AAAA-AAAA-AAAA", accountId: firstLogin.accountId, key: key)
        }
        #expect(try await first.pairingInvites().count == 1)
    }

    @Test("Con el kit de recuperación, sin otra computadora")
    func recovers() async throws {
        let (first, firstLogin) = try await signIn()
        let created = try await AccountFlows.createKey(api: first, accountId: firstLogin.accountId)
        let (second, secondLogin) = try await signIn()

        await #expect(throws: VaultError.wrongCode) {
            try await AccountFlows.recover(api: second, accountId: secondLogin.accountId, code: RecoveryKit.generate().code)
        }
        #expect(try await second.account().approved == false)
        #expect(try await AccountFlows.recover(api: second, accountId: secondLogin.accountId, code: created.recoveryCode) == created.key)
        #expect(try await second.account().approved)
    }

    @Test("Un kit nuevo reemplaza al anterior")
    func newKit() async throws {
        let (first, login) = try await signIn()
        let created = try await AccountFlows.createKey(api: first, accountId: login.accountId)
        let code = try await AccountFlows.newRecoveryKit(api: first, accountId: login.accountId, key: created.key)
        let (second, secondLogin) = try await signIn()
        await #expect(throws: VaultError.wrongCode) {
            try await AccountFlows.recover(api: second, accountId: secondLogin.accountId, code: created.recoveryCode)
        }
        #expect(try await second.account().approved == false)
        #expect(try await AccountFlows.recover(api: second, accountId: secondLogin.accountId, code: code) == created.key)
    }

    @Test("Una computadora que sacaste no vuelve con un kit que se hizo antes")
    func removedDeviceKit() async throws {
        let (first, firstLogin) = try await signIn()
        let created = try await AccountFlows.createKey(api: first, accountId: firstLogin.accountId)
        let (stolen, stolenLogin) = try await signIn()
        _ = try await AccountFlows.recover(api: stolen, accountId: stolenLogin.accountId, code: created.recoveryCode)
        let kit = try await AccountFlows.newRecoveryKit(api: stolen, accountId: stolenLogin.accountId, key: created.key)
        try await first.removeDevice(stolenLogin.deviceId)
        #expect(try await first.account().kitRevoked == true)

        let (back, backLogin) = try await signIn()
        await #expect(throws: AccountAPIError.server(status: 403, code: "kit_revoked")) {
            try await AccountFlows.recover(api: back, accountId: backLogin.accountId, code: kit)
        }
        let mine = try await AccountFlows.newRecoveryKit(api: first, accountId: firstLogin.accountId, key: created.key)
        #expect(try await first.account().kitRevoked == false)
        #expect(try await AccountFlows.recover(api: back, accountId: backLogin.accountId, code: mine) == created.key)
    }

    @Test("Los nombres de las computadoras viajan cifrados")
    func names() async throws {
        let (first, login) = try await signIn()
        let key = try await AccountFlows.createKey(api: first, accountId: login.accountId).key
        try await AccountFlows.setName("Mac de la oficina", api: first, deviceId: login.deviceId, key: key)
        let device = try #require(try await first.devices().first)
        let label = try #require(device.label)
        #expect(!String(decoding: label, as: UTF8.self).contains("oficina"))
        #expect(try DeviceLabel.open(label, device: device.id, key: key) == "Mac de la oficina")
    }

    @Test("Errores: código equivocado, sin conexión y una computadora que sacaron")
    func errors() async throws {
        let api = AccountAPI(server: URL(string: "https://api.test")!, transport: server)
        let request = try await api.requestCode(email: email)
        await #expect(throws: AccountAPIError.server(status: 422, code: "invalid_code")) {
            try await api.verify(email: email, code: "000000x", request: request)
        }
        let (signedIn, login) = try await signIn()
        _ = try await AccountFlows.createKey(api: signedIn, accountId: login.accountId)
        server.offline = true
        await #expect(throws: AccountAPIError.offline) { try await signedIn.account() }
        server.offline = false
        try await signedIn.removeDevice(login.deviceId)
        await #expect(throws: AccountAPIError.signedOut) { try await signedIn.account() }
    }
}
