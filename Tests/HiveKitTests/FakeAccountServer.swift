import CryptoKit
import Foundation
@testable import HiveCore

/// El servidor de la cuenta en memoria, con las mismas reglas que `havebee-api` para entrar, aprobar
/// computadoras y el kit. Los códigos del mail quedan en `mailbox` en lugar de mandarse.
final class FakeAccountServer: HTTPTransport, @unchecked Sendable {
    struct Account {
        let id: UUID
        let email: String
        var recoveryProofHash: String?
        var recoveryWrap: Data?
        var kitRevoked = false
        var deletionDueAt: Date?
    }

    struct Device {
        let id: UUID
        let accountId: UUID
        var approved = false
        /// «setup», «pairing» o «kit».
        var approvedVia: String?
        var label: Data?
        let createdAt: Date
        /// El orden en que entraron (la primera crea la clave).
        let order: Int
    }

    struct Pairing {
        let id: UUID
        let accountId: UUID
        let deviceId: UUID
        let publicKey: Data
        let tag: Data
        var approval: [String: String]?
        let expiresAt: Date
    }

    private let lock = NSLock()
    private var accounts: [UUID: Account] = [:]
    private var devices: [UUID: Device] = [:]
    private var tokens: [String: UUID] = [:]
    private var codes: [String: (code: String, purpose: String)] = [:]
    private var pairings: [UUID: Pairing] = [:]
    /// Cuántas computadoras entraron, para saber cuál fue la primera de cada cuenta.
    private var joined = 0
    struct StoredObject {
        var version: Int
        var seq: Int
        var head: Data?
        var parts: [Data]
        var bulk: Bool
        var deleted: Bool { head == nil }
    }

    struct Upload {
        let accountId: UUID
        let bulk: Bool
        var parts: [Int: Data] = [:]
    }

    private var objects: [UUID: [UUID: StoredObject]] = [:]
    private var uploads: [UUID: Upload] = [:]
    private var seqs: [UUID: Int] = [:]
    /// Espacio de cada cuenta; para probar una cuenta llena.
    var quotaBytes = 10_737_418_240
    /// Pedidos de partes y de heads sueltos, para ver que la lista de cambios alcanza.
    private(set) var partReads = 0
    private(set) var headReads = 0
    /// El último código mandado a cada mail.
    private(set) var mailbox: [String: String] = [:]
    var offline = false
    /// Contesta 401 a todo, como un proxy mal configurado.
    var unauthorized = false
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func setNow(_ date: Date) { lock.withLock { now = date } }

    static func request(for email: String) -> String {
        SHA256.hash(data: Data(email.lowercased().utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func code(for email: String) -> String? { lock.withLock { mailbox[email.lowercased()] } }
    func device(_ id: UUID) -> Device? { lock.withLock { devices[id] } }
    func account(email: String) -> Account? { lock.withLock { accounts.values.first { $0.email.lowercased() == email.lowercased() } } }
    func pairingCount() -> Int { lock.withLock { pairings.count } }
    func advance(_ seconds: TimeInterval) { lock.withLock { now += seconds } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if offline { throw AccountAPIError.offline }
        let (status, body) = lock.withLock { unauthorized ? (401, ["message": "Unauthenticated."]) : handle(request) }
        let data = try (body as? Data) ?? JSONSerialization.data(withJSONObject: body)
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    // MARK: - Para simular un servidor que hace trampa

    /// Los objetos de la única cuenta (o de la del mail).
    private func store(_ email: String?) -> [UUID: StoredObject] {
        if let email, let account = accounts.values.first(where: { $0.email == email.lowercased() }) { return objects[account.id] ?? [:] }
        return objects.values.first ?? [:]
    }

    func stored(_ id: UUID, email: String? = nil) -> StoredObject? { lock.withLock { store(email)[id] } }
    func objectCount(email: String? = nil) -> Int { lock.withLock { store(email).values.filter { !$0.deleted }.count } }
    /// Lo que ocupan las partes de la cuenta, como lo cuenta el límite.
    func usage(email: String? = nil) -> Int { lock.withLock { store(email).values.reduce(0) { $0 + $1.parts.reduce(0) { $0 + $1.count } } } }

    /// Cambia el objeto como si lo hubiera escrito alguien, sin pasar por las reglas.
    func tamper(_ id: UUID, _ change: (inout StoredObject) -> Void) {
        lock.withLock {
            guard let accountId = objects.first(where: { $0.value[id] != nil })?.key, var object = objects[accountId]?[id] else { return }
            change(&object)
            let seq = (seqs[accountId] ?? 0) + 1
            seqs[accountId] = seq
            object.version += 1
            object.seq = seq
            objects[accountId]?[id] = object
        }
    }

    // MARK: - Rutas

    private func handle(_ request: URLRequest) -> (Int, Any) {
        // Como la limpieza de cada hora del servidor: las cuentas cuyo borrado llegó se borran.
        for account in accounts.values where account.deletionDueAt.map({ $0 <= now }) == true {
            for device in devices.values where device.accountId == account.id { remove(device: device.id) }
            accounts[account.id] = nil
            objects[account.id] = nil
        }
        let method = request.httpMethod ?? "GET"
        let parts = request.url!.path.split(separator: "/").map(String.init).dropFirst()  // sin "v1"
        let path = parts.joined(separator: "/")
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let json = body.compactMapValues { $0 as? String }
        let query = Dictionary(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.map { ($0.name, $0.value ?? "") } ?? [],
                               uniquingKeysWith: { $1 })

        switch (method, path) {
        case ("POST", "auth/code"):
            let email = json["email"]!.lowercased()
            let code = String(format: "%06d", Int.random(in: 0...999_999))
            let request = Self.request(for: email)
            codes[email] = (code, "login")
            mailbox[email] = code
            return (202, ["sent": true, "request": request])
        case ("POST", "auth/verify"):
            let email = json["email"]!.lowercased()
            guard let stored = codes[email], stored.purpose == "login", stored.code == json["code"],
                  json["request"] == Self.request(for: email) else { return error(422, "invalid_code") }
            codes[email] = nil
            let account = accounts.values.first { $0.email == email } ?? Account(id: UUID(), email: email)
            accounts[account.id] = account
            joined += 1
            let device = Device(id: UUID(), accountId: account.id, createdAt: now, order: joined)
            devices[device.id] = device
            let token = "\(device.id.uuidString)|\(UUID().uuidString)"
            tokens[token] = device.id
            return (201, ["token": token, "account_id": account.id.uuidString.lowercased(),
                          "device_id": device.id.uuidString.lowercased(), "has_key": account.recoveryWrap != nil])
        default:
            break
        }

        guard let token = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: ""),
              let deviceId = tokens[token], var me = devices[deviceId], var account = accounts[me.accountId] else {
            return error(401, "unauthenticated")
        }
        let approved = me.approved && account.recoveryWrap != nil

        switch (method, path) {
        case ("GET", "account"):
            return (200, ["id": account.id.uuidString.lowercased(), "email": account.email, "has_key": account.recoveryWrap != nil, "kit_revoked": account.kitRevoked,
                          "approved": me.approved, "usage_bytes": 0, "quota_bytes": 10_737_418_240,
                          "deletion_due_at": account.deletionDueAt.map(iso) as Any? ?? NSNull(), "created_at": iso(now)])
        case ("POST", "account/setup"):
            let first = devices.values.filter { $0.accountId == account.id }.min { $0.order < $1.order }
            guard first?.id == me.id else { return error(403, "not_first_device") }
            guard account.recoveryWrap == nil else { return error(409, "already_set_up") }
            account.recoveryProofHash = json["recovery_proof_hash"]
            account.recoveryWrap = Data(base64Encoded: json["recovery_wrap"]!)
            accounts[account.id] = account
            me.approved = true
            me.approvedVia = "setup"
            devices[me.id] = me
            return (200, ["approved": true])
        case ("POST", "account/recover"):
            guard let wrap = account.recoveryWrap else { return error(409, "no_key") }
            let proof = Vault.unhex(json["proof"] ?? "") ?? Data()
            guard Vault.hex(Data(SHA256.hash(data: proof))) == account.recoveryProofHash else { return error(403, "wrong_proof") }
            guard !account.kitRevoked else { return error(403, "kit_revoked") }
            if !me.approved {
                me.approved = true
                me.approvedVia = "kit"
                devices[me.id] = me
                pairings = pairings.filter { $0.value.deviceId != me.id }
            }
            return (200, ["recovery_wrap": wrap.base64EncodedString(), "approved": true])
        case ("DELETE", "devices/me"):
            remove(device: me.id)
            return (204, [:])
        case ("POST", "pairing"):
            guard !me.approved else { return error(409, "already_approved") }
            let id = UUID(uuidString: json["id"]!)!
            pairings = pairings.filter { $0.value.deviceId != me.id }
            pairings[id] = Pairing(id: id, accountId: account.id, deviceId: me.id, publicKey: Data(base64Encoded: json["public_key"]!)!,
                                   tag: Data(base64Encoded: json["tag"]!)!, approval: nil, expiresAt: now + 600)
            return (201, ["id": id.uuidString.lowercased(), "expires_at": iso(now + 600)])
        case ("POST", "account/delete-code"):
            let code = String(format: "%06d", Int.random(in: 0...999_999))
            codes[account.email] = (code, "delete")
            mailbox[account.email] = code
            return (202, ["sent": true])
        case ("DELETE", "account"):
            guard let stored = codes[account.email], stored.purpose == "delete", stored.code == json["code"] else { return error(422, "invalid_code") }
            codes[account.email] = nil
            // Siempre a las 72 horas, también desde una aprobada (S7 de docs/specs/seguridad-cuenta.md).
            account.deletionDueAt = account.deletionDueAt ?? now + 72 * 3600
            accounts[account.id] = account
            return (202, ["deletion_due_at": iso(account.deletionDueAt!)])
        default:
            break
        }

        if parts.first == "pairing", parts.count == 2, let id = UUID(uuidString: parts.last!) {
            guard let pairing = pairings[id], pairing.accountId == account.id, pairing.expiresAt > now else { return error(404, "not_found") }
            if method == "GET" {
                guard pairing.deviceId == me.id else { return error(404, "not_found") }
                return (200, ["status": pairing.approval == nil ? "waiting" : "approved", "approval": pairing.approval as Any? ?? NSNull()])
            }
            if method == "DELETE", pairing.deviceId == me.id || me.approved {
                pairings[id] = nil
                return (204, [:])
            }
        }

        guard approved else { return error(403, "device_not_approved") }

        switch (method, path) {
        case ("PUT", "account/recovery"):
            account.recoveryWrap = Data(base64Encoded: json["recovery_wrap"]!)
            account.recoveryProofHash = json["recovery_proof_hash"]
            account.kitRevoked = false
            accounts[account.id] = account
            return (200, ["updated": true])
        case ("DELETE", "account/deletion"):
            account.deletionDueAt = nil
            accounts[account.id] = account
            return (200, ["deletion_due_at": NSNull()])
        case ("GET", "devices"):
            let list = devices.values.filter { $0.accountId == account.id }.sorted { $0.createdAt < $1.createdAt }
            return (200, ["devices": list.map { device -> [String: Any] in
                ["id": device.id.uuidString.lowercased(), "label": device.label?.base64EncodedString() as Any? ?? NSNull(),
                 "approved": device.approved, "approved_via": device.approvedVia as Any? ?? NSNull(),
                 "current": device.id == me.id, "created_at": iso(device.createdAt),
                 "last_seen_at": device.approved ? iso(now) : NSNull()]
            }])
        case ("PUT", "devices/me"):
            me.label = Data(base64Encoded: json["label"]!)
            devices[me.id] = me
            return (200, ["updated": true])
        case ("GET", "pairing"):
            let open = pairings.values.filter { $0.accountId == account.id && $0.approval == nil && $0.expiresAt > now }
            return (200, ["requests": open.map { pairing -> [String: Any] in
                ["id": pairing.id.uuidString.lowercased(), "public_key": pairing.publicKey.base64EncodedString(),
                 "tag": pairing.tag.base64EncodedString(), "created_at": iso(now), "expires_at": iso(pairing.expiresAt)]
            }])
        default:
            break
        }

        if parts.first == "pairing", parts.count == 3, parts.last == "approve", let id = UUID(uuidString: parts[parts.startIndex + 1]) {
            guard var pairing = pairings[id], pairing.accountId == account.id, pairing.expiresAt > now else { return error(404, "not_found") }
            guard pairing.approval == nil else { return error(409, "already_approved") }
            pairing.approval = ["encapsulated_key": json["encapsulated_key"]!, "ciphertext": json["ciphertext"]!, "tag": json["tag"]!]
            pairings[id] = pairing
            // La que pidió queda aprobada acá mismo, como en `havebee-api`.
            if var device = devices[pairing.deviceId], !device.approved {
                device.approved = true
                device.approvedVia = "pairing"
                devices[device.id] = device
            }
            return (200, ["approved": true])
        }
        if method == "DELETE", parts.first == "devices", parts.count == 2, let id = UUID(uuidString: parts.last!) {
            guard let device = devices[id], device.accountId == account.id else { return error(404, "not_found") }
            if device.approved {
                account.kitRevoked = true
                accounts[account.id] = account
            }
            remove(device: device.id)
            return (204, [:])
        }
        if parts.first == "objects" || parts.first == "uploads" {
            return handleObjects(method, Array(parts), body: body, query: query, raw: request.httpBody ?? Data(), account: account.id)
        }
        return error(404, "not_found")
    }

    private func handleObjects(_ method: String, _ parts: [String], body: [String: Any], query: [String: String], raw: Data,
                               account: UUID) -> (Int, Any) {
        var mine = objects[account] ?? [:]
        defer { objects[account] = mine }
        switch (method, parts.count, parts[0]) {
        case ("GET", 1, "objects"):
            let since = Int(query["since"] ?? "0") ?? 0
            let limit = Int(query["limit"] ?? "500") ?? 500
            let rows = mine.filter { $0.value.seq > since }.sorted { $0.value.seq < $1.value.seq }
            let page = rows.prefix(limit)
            return (200, ["objects": page.map { id, object -> [String: Any] in
                ["id": id.uuidString.lowercased(), "version": object.version, "seq": object.seq, "parts": object.parts.count,
                 "bytes": object.parts.reduce(0) { $0 + $1.count }, "deleted": object.deleted,
                 "head": object.head?.base64EncodedString() as Any? ?? NSNull(), "updated_at": iso(now)]
            }, "cursor": page.last?.value.seq ?? since, "more": rows.count > limit])
        case ("GET", 2, "objects"):
            guard let id = UUID(uuidString: parts[1]), let object = mine[id], let head = object.head else { return error(404, "not_found") }
            headReads += 1
            return (200, ["id": parts[1], "version": object.version, "parts": object.parts.count, "head": head.base64EncodedString()])
        case ("GET", 4, "objects"):
            guard let id = UUID(uuidString: parts[1]), let object = mine[id], !object.deleted, let index = Int(parts[3]),
                  object.parts.indices.contains(index) else { return error(404, "not_found") }
            partReads += 1
            return (200, object.parts[index])
        case ("POST", 1, "uploads"):
            let id = UUID()
            uploads[id] = Upload(accountId: account, bulk: body["bulk"] as? Bool ?? false)
            return (201, ["id": id.uuidString.lowercased(), "expires_at": iso(now + 86_400)])
        case ("PUT", 4, "uploads"):
            guard let id = UUID(uuidString: parts[1]), uploads[id]?.accountId == account, let index = Int(parts[3]) else {
                return error(404, "not_found")
            }
            guard raw.count <= 4 * 1024 * 1024 + 1024 else { return error(413, "part_too_large") }
            uploads[id]?.parts[index] = raw
            return (200, ["index": index, "size": raw.count])
        case ("DELETE", 2, "uploads"):
            if let id = UUID(uuidString: parts[1]) { uploads[id] = nil }
            return (204, [:])
        case ("POST", 3, "objects") where parts[2] == "commit":
            guard let id = UUID(uuidString: parts[1]), let head = (body["head"] as? String).flatMap({ Data(base64Encoded: $0) }),
                  let expected = (body["expected_version"] as? NSNumber)?.intValue else { return error(422, "invalid_field") }
            let current = mine[id]
            guard expected == (current?.version ?? 0) else { return (409, ["error": "version_conflict", "version": current?.version ?? 0]) }
            let append = body["mode"] as? String == "append"
            if append && current?.deleted != false { return (409, ["error": "version_conflict", "version": current?.version ?? 0]) }
            var staged: [Data] = []
            var bulk = false
            if let uploadId = (body["upload_id"] as? String).flatMap(UUID.init(uuidString:)) {
                guard let upload = uploads[uploadId], upload.accountId == account else { return error(404, "not_found") }
                guard upload.parts.keys.sorted() == Array(0..<upload.parts.count) else { return error(422, "missing_parts") }
                staged = upload.parts.keys.sorted().map { upload.parts[$0]! }
                bulk = upload.bulk
                uploads[uploadId] = nil
            }
            let kept = append ? current?.parts ?? [] : []
            let usage = mine.filter { $0.key != id }.values.reduce(0) { $0 + $1.parts.reduce(0) { $0 + $1.count } }
            if usage + (kept + staged).reduce(0, { $0 + $1.count }) > quotaBytes {
                return (507, ["error": "quota_exceeded", "message": "llena"])
            }
            let seq = (seqs[account] ?? 0) + 1
            seqs[account] = seq
            mine[id] = StoredObject(version: (current?.version ?? 0) + 1, seq: seq, head: head, parts: kept + staged, bulk: bulk)
            return (200, ["version": mine[id]!.version, "seq": seq])
        case ("DELETE", 2, "objects"):
            guard let id = UUID(uuidString: parts[1]), let current = mine[id], !current.deleted else { return error(404, "not_found") }
            guard Int(query["version"] ?? "") == current.version else { return (409, ["error": "version_conflict", "version": current.version]) }
            let seq = (seqs[account] ?? 0) + 1
            seqs[account] = seq
            mine[id] = StoredObject(version: current.version + 1, seq: seq, head: nil, parts: [], bulk: false)
            return (200, ["version": current.version + 1, "seq": seq])
        default:
            return error(404, "not_found")
        }
    }

    private func remove(device id: UUID) {
        devices[id] = nil
        tokens = tokens.filter { $0.value != id }
    }

    private func error(_ status: Int, _ code: String) -> (Int, Any) { (status, ["error": code, "message": code]) }

    private func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}
