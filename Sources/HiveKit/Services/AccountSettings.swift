import Foundation
import HiveCore
import Security

/// Lo que esta computadora guarda de la cuenta. Va entero en el llavero, nunca en disco suelto.
public struct AccountCredentials: Codable, Equatable, Sendable {
    public var server: URL
    public var email: String
    public var accountId: UUID
    public var deviceId: UUID
    public var token: String
    /// La clave de la cuenta. Nil mientras esta computadora no está aprobada.
    public var key: Data?
    /// El pedido para que la apruebe otra, mientras espera.
    public var pairing: DevicePairing.Pending?
    /// Cuándo se hizo el pedido: a los 15 minutos vence acá, diga lo que diga el servidor.
    public var pairingStarted: Date?
    /// Ya escribiste el grupo del kit que se te pidió: lo guardaste.
    public var kitSaved: Bool

    public init(server: URL, email: String, accountId: UUID, deviceId: UUID, token: String, key: Data? = nil,
                pairing: DevicePairing.Pending? = nil, kitSaved: Bool = true) {
        self.server = server
        self.email = email
        self.accountId = accountId
        self.deviceId = deviceId
        self.token = token
        self.key = key
        self.pairing = pairing
        self.kitSaved = kitSaved
    }

    public var accountKey: AccountKey? { key.flatMap(AccountKey.init(bytes:)) }
}

/// Dónde se guardan las credenciales. Es un protocolo para que los tests no toquen el llavero.
public protocol AccountSecretStoring: AnyObject, Sendable {
    func load() throws -> AccountCredentials?
    func save(_ credentials: AccountCredentials) throws
    func delete() throws
}

public enum AccountKeychainError: Error, Equatable {
    case status(OSStatus)

    public var message: String {
        switch self {
        case .status(errSecUserCanceled), .status(errSecAuthFailed):
            String(localized: "No me diste permiso para usar el llavero. Sin eso Havebee no puede guardar la clave de tu cuenta.")
        case .status(let status):
            String(localized: "No pude usar el llavero de la Mac (\((SecCopyErrorMessageString(status, nil) as String?) ?? "error \(status)")).")
        }
    }
}

/// En el llavero de inicio de sesión de esta Mac: solo esta app lo lee sin pedirte permiso, y no se
/// sincroniza con iCloud.
public final class AccountKeychain: AccountSecretStoring, @unchecked Sendable {
    let service: String
    let account = "cuenta"

    public init(service: String = "com.havebee.account") {
        self.service = service
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    public func load() throws -> AccountCredentials? {
        var query = self.query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw AccountKeychainError.status(status) }
        // Si no se entiende (otra versión, algo roto), es como no tener cuenta: se vuelve a entrar.
        return try? JSONDecoder().decode(AccountCredentials.self, from: data)
    }

    public func save(_ credentials: AccountCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw AccountKeychainError.status(update) }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = String(localized: "Cuenta de Havebee")
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw AccountKeychainError.status(status) }
    }

    public func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AccountKeychainError.status(status) }
    }
}

/// En memoria: para los tests y las capturas.
public final class MemoryAccountSecrets: AccountSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: AccountCredentials?

    public init(_ credentials: AccountCredentials? = nil) {
        stored = credentials
    }

    public var credentials: AccountCredentials? { lock.withLock { stored } }
    public func load() throws -> AccountCredentials? { lock.withLock { stored } }
    public func save(_ credentials: AccountCredentials) throws { lock.withLock { stored = credentials } }
    public func delete() throws { lock.withLock { stored = nil } }
}

/// La cuenta de Havebee desde la app: el servidor, el llavero y el nombre de esta computadora.
public struct AccountEnvironment: @unchecked Sendable {
    public var server: URL
    public var transport: HTTPTransport
    public var secrets: AccountSecretStoring
    public var deviceName: () -> String
    /// Cada cuánto pregunta la computadora nueva si ya la aprobaron, y la aprobada si hay pedidos.
    public var pollInterval: Duration
    /// Se muestra la pestaña Cuenta. Hasta que el servidor esté publicado, solo con uno de prueba.
    public var isAvailable: Bool
    /// Cada cuánto se fija si cambió algo en la cuenta, y cuánto espera para subir lo que cambiaste
    /// acá. Nil: solo cuando se pide (los tests).
    public var syncInterval: Duration?
    public var uploadDelay: TimeInterval
    /// Con la clave en el llavero, cuánto tiene que seguir diciendo el servidor que esta computadora ya no
    /// está en la cuenta antes de borrarla. Así un error suelto (un proxy mal configurado) no la borra.
    public var signOutConfirmation: TimeInterval
    public var now: () -> Date

    public init(server: URL, transport: HTTPTransport, secrets: AccountSecretStoring, deviceName: @escaping () -> String,
                pollInterval: Duration = .seconds(3), isAvailable: Bool = true, syncInterval: Duration? = nil,
                uploadDelay: TimeInterval = 2, signOutConfirmation: TimeInterval = 0, now: @escaping () -> Date = Date.init) {
        self.server = server
        self.transport = transport
        self.secrets = secrets
        self.deviceName = deviceName
        self.pollInterval = pollInterval
        self.isAvailable = isAvailable
        self.syncInterval = syncInterval
        self.uploadDelay = uploadDelay
        self.signOutConfirmation = signOutConfirmation
        self.now = now
    }

    /// Para los tests que no usan la cuenta: sin servidor y con el llavero en memoria.
    public static var disabled: AccountEnvironment {
        AccountEnvironment(server: AccountAPI.defaultServer, transport: OfflineTransport(), secrets: MemoryAccountSecrets(),
                           deviceName: { "Mac" }, isAvailable: false)
    }

    /// El servidor se puede cambiar para probar con uno local: `defaults write <app> accountServer
    /// http://127.0.0.1:8765` o `HAVEBEE_API_URL`. Solo se acepta https, o http a esta misma computadora.
    public static func live(deviceName: String, environment: [String: String] = ProcessInfo.processInfo.environment,
                            defaults: UserDefaults = .standard) -> AccountEnvironment {
        let override = (environment["HAVEBEE_API_URL"] ?? defaults.string(forKey: "accountServer")).flatMap(acceptedServer)
        // Hasta publicar el servidor (C7 en el spec), la cuenta aparece solo con uno de prueba.
        return AccountEnvironment(server: override ?? AccountAPI.defaultServer, transport: URLSessionTransport(),
                                  secrets: AccountKeychain(), deviceName: { deviceName }, isAvailable: override != nil,
                                  syncInterval: .seconds(15), signOutConfirmation: 300)
    }

    static func acceptedServer(_ text: String) -> URL? {
        guard let url = URL(string: text), let host = url.host?.lowercased() else { return nil }
        if url.scheme == "https" { return url }
        return url.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(host) ? url : nil
    }
}

/// Un transporte que nunca llega al servidor.
struct OfflineTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw AccountAPIError.offline }
}
