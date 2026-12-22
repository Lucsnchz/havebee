import Foundation
import HiveCore
import Observation

/// La cuenta de Havebee en esta computadora: entrar, crear la clave, aprobar computadoras, el kit y
/// borrar la cuenta (`docs/specs/cuenta-havebee.md`). La clave de la cuenta vive solo en el llavero.
@MainActor
@Observable
public final class AccountModel {
    public enum Phase: Equatable {
        case loading
        /// Sin cuenta en esta computadora.
        case signedOut
        /// Se mandó el código al mail.
        case awaitingCode(email: String)
        /// Entró, pero espera que la apruebe otra (o usar el kit). `code` es el que se muestra.
        case awaitingApproval(code: String, expired: Bool)
        /// Aprobada: tiene la clave.
        case ready
    }

    /// El kit en pantalla: hay que escribir el grupo `group` (desde 1) para confirmar que se guardó.
    public struct KitPrompt: Equatable {
        public let code: String
        public let group: Int
    }

    /// Una computadora de la cuenta, con el nombre ya descifrado.
    public struct Device: Identifiable, Equatable {
        public let id: UUID
        public let name: String
        public let approved: Bool
        public let current: Bool
        public let lastSeen: Date?
        /// Cómo entró: «setup», «pairing» o «kit».
        public var via: String? = nil
    }

    public private(set) var phase: Phase = .loading {
        didSet { if phase != oldValue { onPhaseChange?(phase) } }
    }
    public private(set) var info: AccountInfo?
    public private(set) var devices: [Device] = []
    public private(set) var invites: [PairingInvite] = []
    public private(set) var kit: KitPrompt?
    /// Hay algo en curso: los botones se deshabilitan.
    public private(set) var busy = false
    /// Lo último que falló, para mostrar.
    public var error: String?
    /// Un aviso que no es un error: «Borraste tu cuenta…».
    public var notice: String?
    /// Cómo va la sincronización, para Ajustes › Cuenta. Lo escribe el store.
    public internal(set) var syncStatus: SyncStatus = .starting
    /// Cuántas cosas de la cuenta no se usan porque no pasaron la verificación.
    public internal(set) var rejectedItems = 0

    public enum SyncStatus: Equatable, Sendable {
        case starting
        case upToDate(Date)
        /// Guardando archivos del historial y conversaciones: cuántos van de cuántos.
        case saving(done: Int, total: Int)
        case problem(String)
    }

    @ObservationIgnored let environment: AccountEnvironment
    /// El store arranca y para la sincronización con esto.
    @ObservationIgnored var onPhaseChange: ((Phase) -> Void)?
    @ObservationIgnored private(set) var credentials: AccountCredentials?
    /// Desde cuándo el servidor dice que esta computadora ya no está en la cuenta (sin confirmar todavía).
    @ObservationIgnored private var signedOutSince: Date?
    @ObservationIgnored private var approvalTask: Task<Void, Never>?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var loaded = false

    public init(environment: AccountEnvironment) {
        self.environment = environment
    }

    public var email: String? { credentials?.email ?? info?.email }
    public var kitSaved: Bool { credentials?.kitSaved ?? true }
    /// Se anuló al sacar una computadora: hace falta uno nuevo.
    public var kitRevoked: Bool { info?.kitRevoked == true }
    public var deviceName: String { devices.first(where: \.current)?.name ?? environment.deviceName() }

    // MARK: - Arrancar

    /// Lee el llavero una vez y sigue donde quedó.
    public func load() async {
        guard !loaded else { return }
        loaded = true
        let secrets = environment.secrets
        let result = await Task.detached(priority: .userInitiated) { Result { try secrets.load() } }.value
        switch result {
        case .failure(let failure):
            loaded = false
            error = (failure as? AccountKeychainError)?.message ?? failure.localizedDescription
            phase = .signedOut
        case .success(nil):
            phase = .signedOut
        case .success(let stored?):
            credentials = stored
            if stored.accountKey != nil {
                phase = .ready
                await refresh()
            } else if let pairing = stored.pairing {
                phase = .awaitingApproval(code: pairing.code, expired: pairingExpired(stored))
                watchApproval()
            } else {
                // Entró pero no llegó a tener la clave (se cerró la app en el medio).
                await perform { try await self.continueAfterSignIn(hasKey: try await self.api.account().hasKey) }
            }
        }
    }

    var api: AccountAPI {
        AccountAPI(server: credentials?.server ?? environment.server, token: credentials?.token, transport: environment.transport)
    }

    /// Lo que necesita la sincronización, con la cuenta lista.
    struct SyncContext {
        let api: AccountAPI
        let key: AccountKey
        let accountId: UUID
        /// El id de esta computadora en la cuenta, como lo guardan los proyectos.
        let device: String
    }

    var syncContext: SyncContext? {
        guard phase == .ready, let credentials, let key = credentials.accountKey else { return nil }
        return SyncContext(api: api, key: key, accountId: credentials.accountId, device: credentials.deviceId.uuidString.lowercased())
    }

    /// El nombre de otra computadora de la cuenta (por el id que guardan las sesiones).
    public func deviceName(for id: String) -> String {
        devices.first { $0.id.uuidString.lowercased() == id }?.name ?? String(localized: "otra computadora")
    }

    /// Un error de la sincronización: si sacaron esta computadora, vuelve a empezar.
    func syncFailed(_ failure: Error) {
        if case AccountAPIError.signedOut = failure { handle(failure) }
    }

    /// El servidor contestó bien con el token de esta computadora: sigue en la cuenta. Así, para borrar la clave
    /// tienen que ser rechazos seguidos y no dos sueltos.
    func syncAnswered() { signedOutSince = nil }

    // MARK: - Entrar

    /// El pedido del último código (ver `AccountAPI.requestCode`).
    private var codeRequest = ""

    public func sendCode(to email: String) async {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.looksLikeEmail(email) else {
            error = String(localized: "Revisá el mail: tiene que ser como nombre@ejemplo.com.")
            return
        }
        notice = nil
        await perform {
            self.codeRequest = try await self.api.requestCode(email: email)
            self.phase = .awaitingCode(email: email)
        }
    }

    public func verify(code: String) async {
        guard case .awaitingCode(let email) = phase else { return }
        let code = code.filter(\.isNumber)
        guard code.count == 6 else {
            error = String(localized: "El código tiene 6 cifras.")
            return
        }
        await perform {
            let login = try await AccountAPI(server: self.environment.server, transport: self.environment.transport)
                .verify(email: email, code: code, request: self.codeRequest)
            try self.store(AccountCredentials(server: self.environment.server, email: email, accountId: login.accountId,
                                              deviceId: login.deviceId, token: login.token))
            try await self.continueAfterSignIn(hasKey: login.hasKey)
        }
    }

    /// Vuelve a pedir el mail (desde el paso del código).
    public func cancelCode() {
        guard case .awaitingCode = phase else { return }
        error = nil
        phase = .signedOut
    }

    /// La primera computadora crea la clave; las demás piden que las aprueben.
    private func continueAfterSignIn(hasKey: Bool) async throws {
        guard var stored = credentials else { return }
        if hasKey {
            try await startPairing()
            return
        }
        let created = try await AccountFlows.createKey(api: api, accountId: stored.accountId)
        // El kit se muestra antes de guardar: si el llavero fallara, con él se recupera la cuenta.
        kit = Self.prompt(for: created.recoveryCode)
        stored.key = created.key.bytes
        stored.kitSaved = false
        try self.store(stored)
        await becameReady()
    }

    // MARK: - Aprobar esta computadora

    private func startPairing() async throws {
        guard var stored = credentials else { return }
        let pending = try await AccountFlows.startPairing(api: api, accountId: stored.accountId)
        stored.pairing = pending
        stored.pairingStarted = environment.now()
        try self.store(stored)
        phase = .awaitingApproval(code: pending.code, expired: false)
        watchApproval()
    }

    /// Pide un código nuevo cuando venció el anterior.
    public func renewPairing() async {
        await perform { try await self.startPairing() }
    }

    /// Cuánto vale como mucho un pedido para que la apruebe otra. El servidor lo vence antes
    /// (`pairing_ttl_minutes`, 10); esto es por si no lo hace.
    static let pairingLifetime: TimeInterval = 15 * 60

    /// Vencido acá, aunque el servidor lo siga dando por bueno (`docs/specs/seguridad-cuenta.md`, A6).
    private func pairingExpired(_ stored: AccountCredentials) -> Bool {
        guard let started = stored.pairingStarted else { return false }
        return environment.now().timeIntervalSince(started) >= Self.pairingLifetime
    }

    /// Pregunta una vez si otra computadora ya la aprobó.
    public func checkApproval() async {
        guard case .awaitingApproval(_, false) = phase, var stored = credentials, let pending = stored.pairing else { return }
        if pairingExpired(stored) {
            phase = .awaitingApproval(code: pending.code, expired: true)
            try? await api.cancelPairing(pending.request.id)
            return
        }
        do {
            guard let key = try await AccountFlows.finishPairing(api: api, pending: pending) else { return }
            stored.key = key.bytes
            stored.pairing = nil
            stored.pairingStarted = nil
            stored.kitSaved = true
            try self.store(stored)
            await becameReady()
        } catch AccountAPIError.server(_, "not_found") {
            phase = .awaitingApproval(code: pending.code, expired: true)
        } catch {
            handle(error, quiet: true)
        }
    }

    /// Entrar con el kit, sin otra computadora.
    public func recover(with code: String) async {
        guard case .awaitingApproval = phase, var stored = credentials else { return }
        await perform {
            let key = try await AccountFlows.recover(api: self.api, accountId: stored.accountId, code: code)
            stored.key = key.bytes
            stored.pairing = nil
            stored.pairingStarted = nil
            stored.kitSaved = true
            try self.store(stored)
            await self.becameReady()
        }
    }

    private func watchApproval() {
        approvalTask?.cancel()
        let interval = environment.pollInterval
        approvalTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, case .awaitingApproval(_, false) = self.phase else { return }
                await self.checkApproval()
            }
        }
    }

    private func becameReady() async {
        approvalTask?.cancel()
        phase = .ready
        if let stored = credentials, let key = stored.accountKey {
            try? await AccountFlows.setName(environment.deviceName(), api: api, deviceId: stored.deviceId, key: key)
        }
        await refresh()
    }

    // MARK: - Con la cuenta lista

    /// La cuenta, las computadoras y los pedidos para sumar otras.
    public func refresh() async {
        guard phase == .ready, let key = credentials?.accountKey else { return }
        do {
            async let account = api.account()
            async let list = api.devices()
            async let open = api.pairingInvites()
            let (accountInfo, devices, invites) = try await (account, list, open)
            info = accountInfo
            self.devices = devices.map { device in
                let name = device.label.flatMap { try? DeviceLabel.open($0, device: device.id, key: key) }
                return Device(id: device.id, name: name ?? (device.approved ? String(localized: "Computadora sin nombre") : String(localized: "Computadora nueva")),
                              approved: device.approved, current: device.current, lastSeen: device.lastSeenAt, via: device.approvedVia)
            }
            // Esta primero; después las aprobadas por nombre y al final las que esperan.
            .sorted { a, b in
                if a.current != b.current { return a.current }
                if a.approved != b.approved { return a.approved }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            self.invites = invites.sorted { $0.createdAt < $1.createdAt }
            signedOutSince = nil
        } catch {
            handle(error, quiet: true)
        }
    }

    /// Mientras se ve la pestaña Cuenta: revisa si hay computadoras nuevas para aprobar.
    public func startWatching() {
        watchTask?.cancel()
        let interval = environment.pollInterval
        watchTask = Task { [weak self] in
            if self?.loaded == true { await self?.refresh() } else { await self?.load() }
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                if self.phase == .ready, !self.busy { await self.refresh() }
            }
        }
    }

    public func stopWatching() {
        watchTask?.cancel()
        watchTask = nil
    }

    /// Aprueba otra computadora con el código que muestra. Devuelve si se aprobó.
    @discardableResult
    public func approve(_ invite: PairingInvite, code: String) async -> Bool {
        guard let stored = credentials, let key = stored.accountKey else { return false }
        var approved = false
        await perform {
            do {
                try await AccountFlows.approve(api: self.api, invite: invite, code: code, accountId: stored.accountId, key: key)
            } catch VaultError.wrongCode {
                self.error = String(localized: "El código no coincide. Revisá que sea el que muestra la computadora nueva.")
                return
            }
            approved = true
            self.invites.removeAll { $0.id == invite.id }
            self.notice = String(localized: "Listo: la computadora nueva ya puede entrar.")
        }
        if approved { await refresh() }
        return approved
    }

    public func reject(_ invite: PairingInvite) async {
        await perform {
            try await self.api.cancelPairing(invite.id)
            self.invites.removeAll { $0.id == invite.id }
        }
    }

    public func remove(_ device: Device) async {
        guard !device.current else { return }
        var removed = false
        await perform {
            try await self.api.removeDevice(device.id)
            removed = true
        }
        // El servidor anula el kit (la que sacaste pudo hacerse uno): se muestra el nuevo ahí mismo, para no quedar sin ninguno.
        if removed, device.approved { await newKit() }
        await refresh()
    }

    public func rename(to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let stored = credentials, let key = stored.accountKey else { return }
        await perform { try await AccountFlows.setName(String(name.prefix(80)), api: self.api, deviceId: stored.deviceId, key: key) }
        await refresh()
    }

    // MARK: - Kit de recuperación

    /// Un kit nuevo: el anterior deja de servir.
    public func newKit() async {
        guard var stored = credentials, let key = stored.accountKey else { return }
        await perform {
            let code = try await AccountFlows.newRecoveryKit(api: self.api, accountId: stored.accountId, key: key)
            stored.kitSaved = false
            try self.store(stored)
            self.kit = Self.prompt(for: code)
        }
    }

    /// Comprueba el grupo que se pidió. Si está bien, el kit queda guardado y se cierra.
    @discardableResult
    public func confirmKit(_ text: String) -> Bool {
        guard let kit, var stored = credentials else { return false }
        guard RecoveryKit.matches(text, group: kit.group, of: kit.code) else {
            error = String(localized: "Ese no es el grupo \(kit.group). Revisá el kit que guardaste.")
            return false
        }
        stored.kitSaved = true
        do {
            try store(stored)
        } catch {
            handle(error)
            return false
        }
        error = nil
        self.kit = nil
        return true
    }

    /// Cierra el kit sin confirmarlo: sigue el aviso de que falta guardarlo.
    public func dismissKit() {
        kit = nil
    }

    static func prompt(for code: String) -> KitPrompt {
        KitPrompt(code: code, group: Int.random(in: 2...RecoveryKit.groupCount))
    }

    // MARK: - Salir y borrar

    /// Saca esta computadora de la cuenta. No borra nada.
    public func signOut() async {
        await perform {
            do {
                try await self.api.signOut()
            } catch AccountAPIError.signedOut {
                // Ya estaba afuera.
            }
            self.clear(notice: nil)
        }
    }

    public func requestDeleteCode() async -> Bool {
        var sent = false
        await perform {
            try await self.api.requestDeleteCode()
            sent = true
        }
        return sent
    }

    /// Con el código del mail. Se borra a las 72 horas: hasta entonces se cancela desde cualquier
    /// computadora aprobada. Devuelve si salió bien.
    public func deleteAccount(code: String) async -> Bool {
        let code = code.filter(\.isNumber)
        guard code.count == 6 else {
            error = String(localized: "El código tiene 6 cifras.")
            return false
        }
        var done = false
        await perform {
            if let due = try await self.api.deleteAccount(code: code) {
                self.notice = String(localized: "Tu cuenta se va a borrar el \(Self.dateText(due)). Hasta entonces lo podés cancelar desde cualquiera de tus computadoras aprobadas.")
                if let info = self.info {
                    self.info = AccountInfo(id: info.id, email: info.email, hasKey: info.hasKey, approved: info.approved,
                                            usageBytes: info.usageBytes, quotaBytes: info.quotaBytes, deletionDueAt: due,
                                            createdAt: info.createdAt, kitRevoked: info.kitRevoked)
                }
            } else {
                // Un servidor de antes de las 72 horas siempre.
                self.clear(notice: String(localized: "Borraste tu cuenta. Lo que está en esta computadora no se tocó."))
            }
            done = true
        }
        return done
    }

    public func cancelDeletion() async {
        await perform { try await self.api.cancelDeletion() }
        await refresh()
    }

    // MARK: - Por dentro

    private func store(_ stored: AccountCredentials) throws {
        try environment.secrets.save(stored)
        credentials = stored
    }

    private func clear(notice: String?) {
        approvalTask?.cancel()
        rejectedItems = 0
        signedOutSince = nil
        try? environment.secrets.delete()
        credentials = nil
        info = nil
        devices = []
        invites = []
        kit = nil
        phase = .signedOut
        self.notice = notice
    }

    /// Corre un paso, con `busy` y el error para mostrar.
    private func perform(_ work: @escaping () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await work()
        } catch {
            handle(error)
        }
    }

    /// Si sacaron esta computadora o se borró la cuenta, vuelve a empezar. `quiet`: sin conexión no
    /// se muestra nada (es una revisión de fondo).
    private func handle(_ failure: Error, quiet: Bool = false) {
        switch failure {
        case AccountAPIError.signedOut:
            // Con la clave en el llavero, se confirma antes de borrarla (`signOutConfirmation`).
            if phase == .ready, environment.signOutConfirmation > 0 {
                let now = environment.now()
                guard let since = signedOutSince else {
                    signedOutSince = now
                    return
                }
                guard now.timeIntervalSince(since) >= environment.signOutConfirmation else { return }
            }
            clear(notice: String(localized: "Esta computadora ya no está en la cuenta: la sacaron desde otra o se borró la cuenta."))
        case AccountAPIError.offline where quiet:
            break
        case let failure as AccountAPIError:
            error = failure.message
        case VaultError.wrongCode:
            error = String(localized: "Ese kit no es el de esta cuenta, o está mal escrito.")
        case is VaultError:
            error = String(localized: "La respuesta del servidor no pasó la verificación de seguridad. No se usó.")
        case let failure as AccountKeychainError:
            error = failure.message
        default:
            error = failure.localizedDescription
        }
    }

    static func looksLikeEmail(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !text.contains(" ")
            && !parts[1].hasPrefix(".") && !parts[1].hasSuffix(".")
    }

    static func dateText(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).hour().minute().locale(AppLanguage.locale))
    }
}
