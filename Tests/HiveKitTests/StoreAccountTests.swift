import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// La cuenta desde la app: dos o tres computadoras contra el servidor falso, cada una con su llavero.
@MainActor
@Suite("Cuenta en la app")
struct StoreAccountTests {
    let server = FakeAccountServer()
    let email = "ana@example.com"

    func model(_ secrets: MemoryAccountSecrets = MemoryAccountSecrets(), name: String = "Mac de la oficina") -> AccountModel {
        AccountModel(environment: AccountEnvironment(server: URL(string: "https://api.test")!, transport: server, secrets: secrets,
                                                     deviceName: { name }, pollInterval: .seconds(3600)))
    }

    func signIn(_ model: AccountModel) async throws {
        await model.load()
        await model.sendCode(to: email)
        await model.verify(code: try #require(server.code(for: email)))
    }

    /// La primera, con el kit ya confirmado. Devuelve el código del kit.
    func firstDevice(_ secrets: MemoryAccountSecrets = MemoryAccountSecrets()) async throws -> (AccountModel, String) {
        let first = model(secrets)
        try await signIn(first)
        let kit = try #require(first.kit)
        #expect(first.confirmKit(Self.group(kit)))
        return (first, kit.code)
    }

    static func group(_ kit: AccountModel.KitPrompt) -> String {
        String(kit.code.split(separator: "-")[kit.group - 1])
    }

    @Test("Crear la cuenta: el mail, el código, la clave en el llavero y el kit confirmado")
    func creates() async throws {
        let secrets = MemoryAccountSecrets()
        let first = model(secrets)
        await first.load()
        #expect(first.phase == .signedOut)

        await first.sendCode(to: "ana")
        #expect(first.error != nil && first.phase == .signedOut)
        await first.sendCode(to: " Ana@Example.com ")
        #expect(first.phase == .awaitingCode(email: email) && first.error == nil)
        await first.verify(code: "000000")
        #expect(first.error == AccountAPIError.server(status: 422, code: "invalid_code").message)
        #expect(first.phase == .awaitingCode(email: email))

        await first.verify(code: try #require(server.code(for: email)))
        #expect(first.phase == .ready)
        let kit = try #require(first.kit)
        #expect(!first.kitSaved)
        let stored = try #require(secrets.credentials)
        #expect(stored.key?.count == 32 && stored.email == email && !stored.kitSaved)
        #expect(first.devices.map(\.name) == ["Mac de la oficina"] && first.devices.first?.current == true)

        let wrong = kit.group == 2 ? 3 : 2
        #expect(!first.confirmKit(String(kit.code.split(separator: "-")[wrong - 1])))
        #expect(first.kit != nil && first.error != nil)
        #expect(first.confirmKit(Self.group(kit).lowercased()))
        #expect(first.kit == nil && first.kitSaved && secrets.credentials?.kitSaved == true)
    }

    @Test("Sumar otra: la nueva muestra el código, la primera lo escribe y las dos quedan con la misma clave")
    func pairs() async throws {
        let (first, _) = try await firstDevice()
        let secondSecrets = MemoryAccountSecrets()
        let second = model(secondSecrets, name: "PC de casa")
        try await signIn(second)
        guard case .awaitingApproval(let code, false) = second.phase else {
            Issue.record("La segunda debería esperar la aprobación: \(second.phase)")
            return
        }
        #expect(second.kit == nil && secondSecrets.credentials?.pairing != nil)

        await second.checkApproval()
        #expect(second.phase == .awaitingApproval(code: code, expired: false))

        await first.refresh()
        let invite = try #require(first.invites.first)
        #expect(first.devices.contains { !$0.approved })
        #expect(await first.approve(invite, code: "AAAA-AAAA-AAAA-AAAA") == false)
        #expect(first.error?.contains("no coincide") == true && first.invites.count == 1)
        #expect(await first.approve(invite, code: code.lowercased()))
        #expect(first.invites.isEmpty && first.notice != nil)

        await second.checkApproval()
        #expect(second.phase == .ready)
        #expect(secondSecrets.credentials?.key == first.credentials?.key)
        #expect(secondSecrets.credentials?.pairing == nil)
        await first.refresh()
        #expect(Set(first.devices.map(\.name)) == ["Mac de la oficina", "PC de casa"])
        #expect(first.devices.allSatisfy { $0.approved })
    }

    @Test("Entrar con el kit cuando no hay otra computadora a mano")
    func recovers() async throws {
        let (first, kitCode) = try await firstDevice()
        let second = model(name: "PC de casa")
        try await signIn(second)

        await second.recover(with: RecoveryKit.generate().code)
        #expect(second.error != nil)
        guard case .awaitingApproval = second.phase else {
            Issue.record("Con un kit equivocado no debería entrar")
            return
        }
        await second.recover(with: kitCode.lowercased().replacingOccurrences(of: "-", with: " "))
        #expect(second.phase == .ready && second.error == nil)
        #expect(second.credentials?.key == first.credentials?.key && second.kitSaved)
    }

    @Test("Al volver a abrir la app sigue donde quedó: lista, o esperando con el mismo código")
    func resumes() async throws {
        let firstSecrets = MemoryAccountSecrets()
        _ = try await firstDevice(firstSecrets)
        let reopened = model(firstSecrets)
        await reopened.load()
        #expect(reopened.phase == .ready && reopened.devices.count == 1)

        let secondSecrets = MemoryAccountSecrets()
        let second = model(secondSecrets)
        try await signIn(second)
        let waiting = model(secondSecrets)
        await waiting.load()
        #expect(waiting.phase == second.phase)
    }

    @Test("Si se cerró la app después del código y antes de la clave, la crea al volver")
    func resumesBeforeKey() async throws {
        let api = AccountAPI(server: URL(string: "https://api.test")!, transport: server)
        let request = try await api.requestCode(email: email)
        let login = try await api.verify(email: email, code: try #require(server.code(for: email)), request: request)
        let secrets = MemoryAccountSecrets(AccountCredentials(server: api.server, email: email, accountId: login.accountId,
                                                              deviceId: login.deviceId, token: login.token))
        let first = model(secrets)
        await first.load()
        #expect(first.phase == .ready && first.kit != nil && secrets.credentials?.key != nil)
    }

    @Test("El código de aprobación vence y se pide otro")
    func expires() async throws {
        _ = try await firstDevice()
        let second = model()
        try await signIn(second)
        guard case .awaitingApproval(let code, false) = second.phase else { return }
        server.advance(601)
        await second.checkApproval()
        #expect(second.phase == .awaitingApproval(code: code, expired: true))
        await second.renewPairing()
        guard case .awaitingApproval(let renewed, false) = second.phase else {
            Issue.record("Debería tener un código nuevo")
            return
        }
        #expect(renewed != code)
    }

    @Test("El pedido vence acá a los 15 minutos aunque el servidor lo siga dando por bueno, y se cancela")
    func expiresHere() async throws {
        _ = try await firstDevice()
        let secrets = MemoryAccountSecrets()
        let clock = TestClock()
        let second = AccountModel(environment: AccountEnvironment(
            server: URL(string: "https://api.test")!, transport: server, secrets: secrets, deviceName: { "Mac de casa" },
            pollInterval: .seconds(3600), now: { clock.now }))
        try await signIn(second)
        guard case .awaitingApproval(let code, false) = second.phase else {
            Issue.record("Debería estar esperando")
            return
        }
        clock.now += 14 * 60
        await second.checkApproval()
        #expect(second.phase == .awaitingApproval(code: code, expired: false))
        #expect(server.pairingCount() == 1)

        clock.now += 60
        await second.checkApproval()
        #expect(second.phase == .awaitingApproval(code: code, expired: true))
        #expect(server.pairingCount() == 0, "se cancela en el servidor")

        // Al volver a abrir la app sigue vencido.
        let reopened = AccountModel(environment: AccountEnvironment(
            server: URL(string: "https://api.test")!, transport: server, secrets: secrets, deviceName: { "Mac de casa" },
            pollInterval: .seconds(3600), now: { clock.now }))
        await reopened.load()
        #expect(reopened.phase == .awaitingApproval(code: code, expired: true))
    }

    @Test("Sacar una computadora: la otra se entera, borra la clave del llavero y vuelve a empezar")
    func removes() async throws {
        let (first, kitCode) = try await firstDevice()
        let secondSecrets = MemoryAccountSecrets()
        let second = model(secondSecrets)
        try await signIn(second)
        await second.recover(with: kitCode)
        await first.refresh()
        let other = try #require(first.devices.first { !$0.current })
        await first.remove(other)
        #expect(first.devices.count == 1)
        // El kit de antes se anuló: el nuevo se muestra ahí mismo.
        let kit = try #require(first.kit)
        #expect(kit.code != kitCode && !first.kitSaved && !first.kitRevoked)

        await second.refresh()
        #expect(second.phase == .signedOut && second.notice != nil && secondSecrets.credentials == nil)
    }

    @Test("Un 401 suelto no borra la clave: se confirma, y recién a los 5 minutos se sale")
    func confirmsSignOut() async throws {
        let (first, kitCode) = try await firstDevice()
        let secrets = MemoryAccountSecrets()
        let clock = TestClock()
        let second = AccountModel(environment: AccountEnvironment(
            server: URL(string: "https://api.test")!, transport: server, secrets: secrets, deviceName: { "Mac de casa" },
            pollInterval: .seconds(3600), signOutConfirmation: 300, now: { clock.now }))
        try await signIn(second)
        await second.recover(with: kitCode)

        // El servidor contesta 401 un rato y después se arregla: no pasa nada.
        server.unauthorized = true
        await second.refresh()
        clock.now += 299
        await second.refresh()
        #expect(second.phase == .ready && secrets.credentials?.key != nil)
        server.unauthorized = false
        await second.refresh()
        clock.now += 600
        server.unauthorized = true
        await second.refresh()
        #expect(second.phase == .ready, "se volvió a empezar a contar")

        // Dos rechazos separados, con la sincronización andando en el medio: tampoco.
        second.syncAnswered()
        clock.now += 600
        await second.refresh()
        #expect(second.phase == .ready, "no fueron seguidos")

        // Si de verdad la sacaron, a los 5 minutos de seguir así se sale y borra la clave.
        server.unauthorized = false
        await first.refresh()
        await first.remove(try #require(first.devices.first { !$0.current }))
        clock.now += 300
        await second.refresh()
        #expect(second.phase == .signedOut && second.notice != nil && secrets.credentials == nil)
    }

    @Test("Un kit nuevo: el anterior deja de servir")
    func newKit() async throws {
        let (first, oldCode) = try await firstDevice()
        await first.newKit()
        let kit = try #require(first.kit)
        #expect(!first.kitSaved && kit.code != oldCode)
        #expect(first.confirmKit(Self.group(kit)))

        let second = model()
        try await signIn(second)
        await second.recover(with: oldCode)
        #expect(second.phase != .ready)
        await second.recover(with: kit.code)
        #expect(second.phase == .ready)
    }

    @Test("Salir y borrar la cuenta")
    func signsOutAndDeletes() async throws {
        let firstSecrets = MemoryAccountSecrets()
        let (first, kitCode) = try await firstDevice(firstSecrets)
        let second = model()
        try await signIn(second)
        await second.recover(with: kitCode)

        await second.signOut()
        #expect(second.phase == .signedOut && second.notice == nil)

        #expect(await first.requestDeleteCode())
        #expect(await first.deleteAccount(code: "000000") == false)
        #expect(first.phase == .ready)
        #expect(await first.deleteAccount(code: try #require(server.code(for: email))))
        // También desde una aprobada se borra recién a las 72 horas.
        #expect(first.phase == .ready && first.notice?.contains("se va a borrar") == true)
        #expect(first.info?.deletionDueAt != nil && server.account(email: email) != nil)
        server.advance(71 * 3600)
        await first.refresh()
        #expect(first.phase == .ready)
        server.advance(2 * 3600)
        await first.refresh()
        #expect(first.phase == .signedOut && server.account(email: email) == nil && firstSecrets.credentials == nil)
    }

    @Test("Desde una computadora sin aprobar el borrado queda para dentro de 72 horas y se cancela desde una aprobada")
    func delayedDeletion() async throws {
        let (first, _) = try await firstDevice()
        let second = model()
        try await signIn(second)
        #expect(await second.requestDeleteCode())
        #expect(await second.deleteAccount(code: try #require(server.code(for: email))))
        #expect(second.notice?.contains("se va a borrar") == true)
        guard case .awaitingApproval = second.phase else {
            Issue.record("Sigue esperando: el borrado no es inmediato")
            return
        }

        await first.refresh()
        #expect(first.info?.deletionDueAt != nil)
        await first.cancelDeletion()
        #expect(first.info?.deletionDueAt == nil)
    }

    @Test("Sin conexión: avisa al tocar algo y no molesta en las revisiones de fondo")
    func offline() async throws {
        let (first, _) = try await firstDevice()
        server.offline = true
        await first.refresh()
        #expect(first.error == nil && first.phase == .ready)
        await first.newKit()
        #expect(first.error == AccountAPIError.offline.message)
        server.offline = false
    }

    @Test("Solo se acepta un servidor seguro o uno en esta misma computadora")
    func servers() {
        #expect(AccountEnvironment.acceptedServer("https://api.havebee.com") != nil)
        #expect(AccountEnvironment.acceptedServer("http://127.0.0.1:8765") != nil)
        #expect(AccountEnvironment.acceptedServer("http://localhost:8000") != nil)
        #expect(AccountEnvironment.acceptedServer("http://api.havebee.com") == nil)
        #expect(AccountEnvironment.acceptedServer("ftp://127.0.0.1") == nil)
        #expect(AccountEnvironment.live(deviceName: "Mac", environment: [:], defaults: UserDefaults(suiteName: UUID().uuidString)!).isAvailable == false)
        #expect(AccountEnvironment.live(deviceName: "Mac", environment: ["HAVEBEE_API_URL": "http://127.0.0.1:8765"]).isAvailable)
        #expect(AccountModel.looksLikeEmail("ana@example.com") && !AccountModel.looksLikeEmail("ana@example") && !AccountModel.looksLikeEmail("a b@c.com"))
    }

    // MARK: - Capturas

    let defaults = UserDefaults(suiteName: "cuenta-\(UUID().uuidString)")!

    func check(_ view: some View, size: CGSize, name: String) async {
        let reps = await Snapshot.render(view, size: size, name: name, defaults: defaults, settle: 0.6)
        #expect(reps.count == 2, "No se pudo dibujar \(name)")
        for rep in reps { #expect(Snapshot.distinctColors(rep) > 3, "\(name) parece vacía") }
    }

    @Test("Cada paso de la pestaña Cuenta, en claro y en oscuro")
    func screens() async throws {
        server.setNow(Snapshot.now.addingTimeInterval(-120))
        let first = model()
        await first.load()
        await check(SettingsAccountPane(account: first), size: CGSize(width: 540, height: 260), name: "cuenta-1-entrar")
        await first.sendCode(to: email)
        await check(SettingsAccountPane(account: first), size: CGSize(width: 540, height: 280), name: "cuenta-2-codigo")
        await first.verify(code: try #require(server.code(for: email)))
        let kit = try #require(first.kit)
        await check(RecoveryKitSheet(account: first, kit: kit), size: CGSize(width: 520, height: 400), name: "cuenta-3-kit")
        first.confirmKit(Self.group(kit))

        let second = model(name: "PC de casa")
        try await signIn(second)
        await check(SettingsAccountPane(account: second), size: CGSize(width: 540, height: 560), name: "cuenta-4-esperando")
        await first.refresh()
        first.syncStatus = .upToDate(Snapshot.now.addingTimeInterval(-30))
        await check(SettingsAccountPane(account: first), size: CGSize(width: 540, height: 1100), name: "cuenta-5-lista")
        first.syncStatus = .saving(done: 3, total: 12)
        await check(SettingsAccountPane(account: first), size: CGSize(width: 540, height: 1100), name: "cuenta-7-guardando")
        await check(DeleteAccountSheet(account: first, approved: true), size: CGSize(width: 460, height: 220), name: "cuenta-6-borrar")
    }
}

/// El llavero de verdad, con un nombre de prueba que se borra al terminar. Solo con
/// `HAVEBEE_KEYCHAIN_TEST=1`: escribe en el llavero de inicio de sesión de la Mac.
@Suite("Cuenta: el llavero de la Mac", .enabled(if: ProcessInfo.processInfo.environment["HAVEBEE_KEYCHAIN_TEST"] == "1"))
struct AccountKeychainTests {
    @Test("Guarda, reemplaza, lee y borra las credenciales")
    func roundTrip() throws {
        let keychain = AccountKeychain(service: "com.havebee.account.prueba-\(UUID().uuidString)")
        defer { try? keychain.delete() }
        #expect(try keychain.load() == nil)
        var credentials = AccountCredentials(server: URL(string: "https://api.test")!, email: "ana@example.com", accountId: UUID(),
                                             deviceId: UUID(), token: "token", pairing: DevicePairing.start(accountId: UUID()))
        try keychain.save(credentials)
        #expect(try keychain.load() == credentials)
        credentials.key = AccountKey.generate().bytes
        credentials.pairing = nil
        try keychain.save(credentials)
        #expect(try keychain.load() == credentials)
        try keychain.delete()
        #expect(try keychain.load() == nil)
        try keychain.delete()
    }
}

/// Un reloj que avanza a mano.
final class TestClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}
