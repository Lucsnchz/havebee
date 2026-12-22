import Foundation

/// Manda pedidos HTTP. Es un protocolo para que los tests usen un servidor falso.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// HTTP de verdad, sin caché ni cookies.
public struct URLSessionTransport: HTTPTransport {
    let session: URLSession

    public init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    /// Lo más que se acepta de una respuesta (una parte pesa hasta 4 MB): un servidor que manda más no llena
    /// la memoria de la app.
    public static let maxResponse = 64 << 20

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw AccountAPIError.offline
        }
        guard let http = response as? HTTPURLResponse, http.expectedContentLength <= Self.maxResponse else {
            bytes.task.cancel()
            throw AccountAPIError.invalidResponse
        }
        var data = Data()
        data.reserveCapacity(Int(max(0, http.expectedContentLength)))
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > Self.maxResponse {
                    bytes.task.cancel()
                    throw AccountAPIError.invalidResponse
                }
            }
        } catch let error as AccountAPIError {
            throw error
        } catch {
            throw AccountAPIError.offline
        }
        return (data, http)
    }
}

/// Por qué falló un pedido al servidor de la cuenta.
public enum AccountAPIError: Error, Equatable, Sendable {
    /// Sin conexión, o el servidor no respondió.
    case offline
    /// El token ya no sirve: sacaron esta computadora de la cuenta o se borró la cuenta.
    case signedOut
    /// El servidor contestó con un error: `invalid_code`, `wrong_proof`, `version_conflict`, `too_many`…
    case server(status: Int, code: String)
    /// Otra computadora escribió el objeto antes: `version` es la que tiene ahora el servidor.
    case conflict(version: Int)
    case invalidResponse

    public var code: String? {
        if case .server(_, let code) = self { return code }
        return nil
    }

    /// Para mostrar en la app.
    public var message: String {
        switch self {
        case .offline: String(localized: "No me pude conectar con el servidor de Havebee. Revisá tu conexión.")
        case .signedOut: String(localized: "Esta computadora ya no está en la cuenta.")
        case .invalidResponse: String(localized: "El servidor de Havebee respondió algo que no entiendo.")
        case .conflict: String(localized: "Otra computadora cambió esto al mismo tiempo.")
        case .server(_, let code):
            switch code {
            case "invalid_code": String(localized: "El código no es válido o venció. Pedí uno nuevo.")
            case "wrong_proof": String(localized: "Esa no es la clave de esta cuenta.")
            case "kit_revoked": String(localized: "Ese kit se anuló al sacar una computadora de la cuenta. Usá el más nuevo, o aprobá esta desde otra.")
            case "too_many": String(localized: "Demasiados intentos. Esperá un rato y probá de nuevo.")
            case "quota_exceeded": String(localized: "Tu cuenta llegó a su límite de espacio.")
            case "too_many_objects": String(localized: "Tu cuenta llegó a su límite de cosas guardadas.")
            case "too_many_devices": String(localized: "Tu cuenta ya tiene 20 computadoras. Sacá alguna desde otra y probá de nuevo.")
            case "mail_failed": String(localized: "No pude mandar el mail. Probá de nuevo en un rato.")
            case "not_first_device": String(localized: "La clave la crea la primera computadora que entró a la cuenta.")
            case "server_full": String(localized: "El servidor de Havebee no tiene lugar por ahora.")
            case "device_not_approved": String(localized: "Esta computadora todavía no está aprobada.")
            case "already_set_up": String(localized: "La cuenta ya tiene su clave.")
            case "not_found": String(localized: "Eso ya no está en el servidor.")
            default: String(localized: "El servidor de Havebee rechazó el pedido.")
            }
        }
    }
}

public struct AccountLogin: Decodable, Equatable, Sendable {
    public let token: String
    public let accountId: UUID
    public let deviceId: UUID
    public let hasKey: Bool
}

public struct AccountInfo: Decodable, Equatable, Sendable {
    public let id: UUID
    public let email: String
    public let hasKey: Bool
    public let approved: Bool
    public let usageBytes: Int64
    public let quotaBytes: Int64
    public let deletionDueAt: Date?
    public let createdAt: Date
    /// El kit se anuló al sacar una computadora y todavía no se hizo otro. Nil: un servidor de antes.
    public let kitRevoked: Bool?

    public init(id: UUID, email: String, hasKey: Bool, approved: Bool, usageBytes: Int64, quotaBytes: Int64,
                deletionDueAt: Date?, createdAt: Date, kitRevoked: Bool? = nil) {
        self.id = id
        self.email = email
        self.hasKey = hasKey
        self.approved = approved
        self.usageBytes = usageBytes
        self.quotaBytes = quotaBytes
        self.deletionDueAt = deletionDueAt
        self.createdAt = createdAt
        self.kitRevoked = kitRevoked
    }
}

/// Una computadora de la cuenta. El nombre viene cifrado con la clave de la cuenta.
public struct AccountDevice: Decodable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let label: Data?
    public let approved: Bool
    /// Cómo entró: «setup» (creó la cuenta), «pairing» (la aprobó otra) o «kit».
    public let approvedVia: String?
    public let current: Bool
    public let createdAt: Date
    public let lastSeenAt: Date?
}

/// Una computadora nueva que pide la clave de la cuenta.
public struct PairingInvite: Decodable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let publicKey: Data
    public let tag: Data
    public let createdAt: Date
    public let expiresAt: Date

    public var request: DevicePairing.Request { DevicePairing.Request(id: id, publicKey: publicKey, tag: tag) }
}

/// Un objeto que cambió, en la lista de cambios.
public struct ObjectChange: Decodable, Equatable, Sendable {
    public let id: UUID
    public let version: Int
    public let seq: Int
    public let parts: Int
    public let bytes: Int64
    public let deleted: Bool
    /// El head cifrado. Nil si se borró.
    public let head: Data?

    public init(id: UUID, version: Int, seq: Int, parts: Int, bytes: Int64, deleted: Bool, head: Data?) {
        self.id = id
        self.version = version
        self.seq = seq
        self.parts = parts
        self.bytes = bytes
        self.deleted = deleted
        self.head = head
    }
}

public struct ChangePage: Decodable, Equatable, Sendable {
    public let objects: [ObjectChange]
    public let cursor: Int
    public let more: Bool
}

/// El servidor de la cuenta (`docs/specs/cuenta-havebee.md`). Todo lo que manda ya va cifrado.
public struct AccountAPI: Sendable {
    public static let defaultServer = URL(string: "https://api.havebee.com")!

    public let server: URL
    public var token: String?
    let transport: HTTPTransport

    public init(server: URL = AccountAPI.defaultServer, token: String? = nil, transport: HTTPTransport = URLSessionTransport()) {
        self.server = server
        self.token = token
        self.transport = transport
    }

    // MARK: - Entrar

    /// Devuelve el pedido, que va junto con el código: sin él el código no sirve, así quien sabe tu mail no te
    /// gasta los intentos.
    public func requestCode(email: String) async throws -> String {
        struct Body: Decodable { let request: String }
        return try decode(try await send("POST", "auth/code", json: ["email": email]), as: Body.self).request
    }

    public func verify(email: String, code: String, request: String) async throws -> AccountLogin {
        try decode(try await send("POST", "auth/verify", json: ["email": email, "code": code, "request": request]))
    }

    // MARK: - Cuenta

    public func account() async throws -> AccountInfo {
        try decode(try await send("GET", "account"))
    }

    public func setup(recoveryProofHash: Data, recoveryWrap: Data) async throws {
        _ = try await send("POST", "account/setup", json: ["recovery_proof_hash": Vault.hex(recoveryProofHash),
                                                            "recovery_wrap": recoveryWrap.base64EncodedString()])
    }

    /// Con la prueba del kit: esta computadora queda aprobada y recibe la clave cifrada con el kit.
    public func recover(proof: Data) async throws -> Data {
        struct Body: Decodable { let recoveryWrap: Data }
        return try decode(try await send("POST", "account/recover", json: ["proof": Vault.hex(proof)]), as: Body.self).recoveryWrap
    }

    public func updateRecovery(_ wrap: Data, proofHash: Data) async throws {
        _ = try await send("PUT", "account/recovery", json: ["recovery_wrap": wrap.base64EncodedString(),
                                                             "recovery_proof_hash": Vault.hex(proofHash)])
    }

    public func requestDeleteCode() async throws {
        _ = try await send("POST", "account/delete-code")
    }

    /// Nil si se borró en el momento; la fecha, si se va a borrar más adelante.
    public func deleteAccount(code: String) async throws -> Date? {
        struct Body: Decodable { let deletionDueAt: Date? }
        return try decode(try await send("DELETE", "account", json: ["code": code]), as: Body.self).deletionDueAt
    }

    public func cancelDeletion() async throws {
        _ = try await send("DELETE", "account/deletion")
    }

    // MARK: - Computadoras

    public func devices() async throws -> [AccountDevice] {
        struct Body: Decodable { let devices: [AccountDevice] }
        return try decode(try await send("GET", "devices"), as: Body.self).devices
    }

    public func updateLabel(_ label: Data) async throws {
        _ = try await send("PUT", "devices/me", json: ["label": label.base64EncodedString()])
    }

    public func removeDevice(_ id: UUID) async throws {
        _ = try await send("DELETE", "devices/\(id.uuidString.lowercased())")
    }

    public func signOut() async throws {
        _ = try await send("DELETE", "devices/me")
    }

    // MARK: - Sumar una computadora

    public func createPairing(_ request: DevicePairing.Request) async throws {
        _ = try await send("POST", "pairing", json: ["id": request.id.uuidString.lowercased(),
                                                     "public_key": request.publicKey.base64EncodedString(),
                                                     "tag": request.tag.base64EncodedString()])
    }

    /// La aprobación, o nil mientras nadie la aprobó. Si el pedido venció, falla con `not_found`.
    public func pairingApproval(_ id: UUID) async throws -> DevicePairing.Approval? {
        struct Approval: Decodable { let encapsulatedKey: Data; let ciphertext: Data; let tag: Data }
        struct Body: Decodable { let approval: Approval? }
        guard let approval = try decode(try await send("GET", "pairing/\(id.uuidString.lowercased())"), as: Body.self).approval else { return nil }
        return DevicePairing.Approval(id: id, encapsulatedKey: approval.encapsulatedKey, ciphertext: approval.ciphertext, tag: approval.tag)
    }

    public func pairingInvites() async throws -> [PairingInvite] {
        struct Body: Decodable { let requests: [PairingInvite] }
        return try decode(try await send("GET", "pairing"), as: Body.self).requests
    }

    public func approvePairing(_ approval: DevicePairing.Approval) async throws {
        _ = try await send("POST", "pairing/\(approval.id.uuidString.lowercased())/approve",
                           json: ["encapsulated_key": approval.encapsulatedKey.base64EncodedString(),
                                  "ciphertext": approval.ciphertext.base64EncodedString(),
                                  "tag": approval.tag.base64EncodedString()])
    }

    public func cancelPairing(_ id: UUID) async throws {
        _ = try await send("DELETE", "pairing/\(id.uuidString.lowercased())")
    }

    // MARK: - Objetos

    /// Lo que cambió después de `since`, en orden. Cada objeto trae su head cifrado (nil si se borró).
    public func changes(since: Int, limit: Int = 500) async throws -> ChangePage {
        try decode(try await send("GET", "objects", query: ["since": "\(since)", "limit": "\(limit)"]))
    }

    public func object(_ id: UUID) async throws -> (version: Int, parts: Int, head: Data) {
        struct Body: Decodable { let version: Int; let parts: Int; let head: Data }
        let body = try decode(try await send("GET", "objects/\(Self.path(id))"), as: Body.self)
        return (body.version, body.parts, body.head)
    }

    public func part(_ id: UUID, index: Int) async throws -> Data {
        try await send("GET", "objects/\(Self.path(id))/parts/\(index)")
    }

    /// Abre una subida. `bulk`: conversaciones y paquetes, lo primero que se frena si el servidor se llena.
    public func createUpload(bulk: Bool) async throws -> UUID {
        struct Body: Decodable { let id: UUID }
        return try decode(try await send("POST", "uploads", json: ["bulk": bulk]), as: Body.self).id
    }

    /// Una parte de la subida, numerada desde 0 dentro de la subida.
    public func putPart(upload: UUID, index: Int, data: Data) async throws {
        _ = try await send("PUT", "uploads/\(Self.path(upload))/parts/\(index)", body: data)
    }

    public func discardUpload(_ id: UUID) async throws {
        _ = try await send("DELETE", "uploads/\(Self.path(id))")
    }

    /// Confirma la escritura si el objeto sigue en `expectedVersion` (0 si no existe). Si no, falla con `.conflict`.
    public func commit(_ id: UUID, append: Bool, expectedVersion: Int, head: Data, upload: UUID?) async throws -> (version: Int, seq: Int) {
        struct Body: Decodable { let version: Int; let seq: Int }
        var json: [String: Any] = ["mode": append ? "append" : "replace", "expected_version": expectedVersion,
                                   "head": head.base64EncodedString()]
        if let upload { json["upload_id"] = Self.path(upload) }
        let body = try decode(try await send("POST", "objects/\(Self.path(id))/commit", json: json), as: Body.self)
        return (body.version, body.seq)
    }

    /// Lo borra si sigue en `version`. Queda la marca para las demás computadoras.
    public func deleteObject(_ id: UUID, version: Int) async throws -> (version: Int, seq: Int) {
        struct Body: Decodable { let version: Int; let seq: Int }
        let body = try decode(try await send("DELETE", "objects/\(Self.path(id))", query: ["version": "\(version)"]), as: Body.self)
        return (body.version, body.seq)
    }

    // MARK: - Por dentro

    static func path(_ id: UUID) -> String { id.uuidString.lowercased() }

    func send(_ method: String, _ path: String, query: [String: String] = [:], json: [String: Any]? = nil,
              body: Data? = nil) async throws -> Data {
        var components = URLComponents(url: server.appendingPathComponent("v1/\(path)"), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = components?.url else { throw AccountAPIError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = body == nil ? 30 : 120
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        } else if let body {
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await transport.send(request)
        switch response.statusCode {
        case 200..<300:
            return data
        case 401:
            throw AccountAPIError.signedOut
        case 429:
            throw AccountAPIError.server(status: 429, code: "too_many")
        default:
            let error = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let code = error?["error"] as? String ?? "invalid"
            if response.statusCode == 409, code == "version_conflict" {
                throw AccountAPIError.conflict(version: (error?["version"] as? NSNumber)?.intValue ?? 0)
            }
            throw AccountAPIError.server(status: response.statusCode, code: code)
        }
    }

    func decode<T: Decodable>(_ data: Data, as type: T.Type = T.self) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw AccountAPIError.invalidResponse
        }
    }
}

/// Los pasos de la cuenta que mezclan el cifrado con el servidor.
public enum AccountFlows {
    /// La primera computadora de una cuenta nueva: crea la clave y deja en el servidor la clave cifrada con
    /// el kit y la huella de la prueba del kit. El código del kit se muestra una sola vez y no se guarda.
    public static func createKey(api: AccountAPI, accountId: UUID) async throws -> (key: AccountKey, recoveryCode: String) {
        let key = AccountKey.generate()
        let kit = RecoveryKit.generate()
        try await api.setup(recoveryProofHash: RecoveryKit.proofHash(secret: kit.secret, accountId: accountId),
                            recoveryWrap: try RecoveryKit.wrap(key, secret: kit.secret, accountId: accountId))
        return (key, kit.code)
    }

    /// Entrar con el kit de recuperación: la prueba del kit aprueba esta computadora y trae la clave cifrada.
    /// Falla con `VaultError.wrongCode` si el código está mal escrito o no es el kit de esta cuenta.
    public static func recover(api: AccountAPI, accountId: UUID, code: String) async throws -> AccountKey {
        guard let secret = RecoveryKit.secret(from: code) else { throw VaultError.wrongCode }
        let wrap: Data
        do {
            wrap = try await api.recover(proof: RecoveryKit.proof(secret: secret, accountId: accountId))
        } catch AccountAPIError.server(status: 403, code: "wrong_proof") {
            throw VaultError.wrongCode
        }
        return try RecoveryKit.unwrap(wrap, code: code, accountId: accountId)
    }

    /// En la computadora nueva: crea el pedido. El código de `Pending` se muestra en pantalla.
    public static func startPairing(api: AccountAPI, accountId: UUID) async throws -> DevicePairing.Pending {
        let pending = DevicePairing.start(accountId: accountId)
        try await api.createPairing(pending.request)
        return pending
    }

    /// En la computadora nueva: nil mientras nadie aprobó. El servidor la aprueba cuando la aprueba otra; acá
    /// se saca la clave de la aprobación y se borra el pedido.
    public static func finishPairing(api: AccountAPI, pending: DevicePairing.Pending) async throws -> AccountKey? {
        guard let approval = try await api.pairingApproval(pending.request.id) else { return nil }
        let key = try DevicePairing.accept(approval, pending: pending)
        try? await api.cancelPairing(pending.request.id)
        return key
    }

    /// En una computadora aprobada, con el código que muestra la nueva.
    public static func approve(api: AccountAPI, invite: PairingInvite, code: String, accountId: UUID, key: AccountKey) async throws {
        try await api.approvePairing(try DevicePairing.approve(invite.request, code: code, accountId: accountId, key: key))
    }

    /// Un kit nuevo: el anterior deja de servir.
    public static func newRecoveryKit(api: AccountAPI, accountId: UUID, key: AccountKey) async throws -> String {
        let kit = RecoveryKit.generate()
        try await api.updateRecovery(try RecoveryKit.wrap(key, secret: kit.secret, accountId: accountId),
                                     proofHash: RecoveryKit.proofHash(secret: kit.secret, accountId: accountId))
        return kit.code
    }

    /// El nombre de esta computadora, cifrado.
    public static func setName(_ name: String, api: AccountAPI, deviceId: UUID, key: AccountKey) async throws {
        try await api.updateLabel(try DeviceLabel.seal(name, device: deviceId, key: key))
    }
}
