import CryptoKit
import Foundation
@testable import HiveCore

/// El servidor de la cuenta en memoria, con las mismas reglas que `havebee-api` para entrar, aprobar
/// computadoras y el kit. Los códigos del mail quedan en `mailbox` en lugar de mandarse.
final class FakeAccountServer: HTTPTransport, @unchecked Sendable {
    struct Account {
        let id: UUID
        let email: String
        var proofHash: String?
        var recoveryWrap: Data?
        var deletionDueAt: Date?
    }

    struct Device {
        let id: UUID
        let accountId: UUID
        var approved = false
        var label: Data?
        let createdAt: Date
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
    /// El último código mandado a cada mail.
    private(set) var mailbox: [String: String] = [:]
    var offline = false
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func setNow(_ date: Date) { lock.withLock { now = date } }

    func code(for email: String) -> String? { lock.withLock { mailbox[email.lowercased()] } }
    func device(_ id: UUID) -> Device? { lock.withLock { devices[id] } }
    func account(email: String) -> Account? { lock.withLock { accounts.values.first { $0.email.lowercased() == email.lowercased() } } }
    func pairingCount() -> Int { lock.withLock { pairings.count } }
    func advance(_ seconds: TimeInterval) { lock.withLock { now += seconds } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if offline { throw AccountAPIError.offline }
        let (status, body) = lock.withLock { handle(request) }
        let data = try JSONSerialization.data(withJSONObject: body)
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    // MARK: - Rutas

    private func handle(_ request: URLRequest) -> (Int, Any) {
        let method = request.httpMethod ?? "GET"
        let parts = request.url!.path.split(separator: "/").map(String.init).dropFirst()  // sin "v1"
        let path = parts.joined(separator: "/")
        let json = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]

        switch (method, path) {
        case ("POST", "auth/code"):
            let email = json["email"]!.lowercased()
            let code = String(format: "%06d", Int.random(in: 0...999_999))
            codes[email] = (code, "login")
            mailbox[email] = code
            return (202, ["sent": true])
        case ("POST", "auth/verify"):
            let email = json["email"]!.lowercased()
            guard let stored = codes[email], stored.purpose == "login", stored.code == json["code"] else { return error(422, "invalid_code") }
            codes[email] = nil
            let account = accounts.values.first { $0.email == email } ?? Account(id: UUID(), email: email)
            accounts[account.id] = account
            let device = Device(id: UUID(), accountId: account.id, createdAt: now)
            devices[device.id] = device
            let token = "\(device.id.uuidString)|\(UUID().uuidString)"
            tokens[token] = device.id
            return (201, ["token": token, "account_id": account.id.uuidString.lowercased(),
                          "device_id": device.id.uuidString.lowercased(), "has_key": account.proofHash != nil])
        default:
            break
        }

        guard let token = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: ""),
              let deviceId = tokens[token], var me = devices[deviceId], var account = accounts[me.accountId] else {
            return error(401, "unauthenticated")
        }
        let approved = me.approved && account.proofHash != nil

        switch (method, path) {
        case ("GET", "account"):
            return (200, ["id": account.id.uuidString.lowercased(), "email": account.email, "has_key": account.proofHash != nil,
                          "approved": me.approved, "usage_bytes": 0, "quota_bytes": 10_737_418_240,
                          "deletion_due_at": account.deletionDueAt.map(iso) as Any? ?? NSNull(), "created_at": iso(now)])
        case ("POST", "account/setup"):
            guard account.proofHash == nil else { return error(409, "already_set_up") }
            account.proofHash = json["proof_hash"]
            account.recoveryWrap = Data(base64Encoded: json["recovery_wrap"]!)
            accounts[account.id] = account
            me.approved = true
            devices[me.id] = me
            return (200, ["approved": true])
        case ("GET", "account/recovery"):
            guard let wrap = account.recoveryWrap else { return error(404, "no_key") }
            return (200, ["recovery_wrap": wrap.base64EncodedString()])
        case ("POST", "devices/activate"):
            let proof = Vault.unhex(json["proof"] ?? "") ?? Data()
            guard Vault.hex(Data(SHA256.hash(data: proof))) == account.proofHash else { return error(403, "wrong_proof") }
            me.approved = true
            devices[me.id] = me
            pairings = pairings.filter { $0.value.deviceId != me.id }
            return (200, ["approved": true])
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
            if me.approved {
                for device in devices.values where device.accountId == account.id { remove(device: device.id) }
                accounts[account.id] = nil
                return (200, ["deleted": true])
            }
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
                 "approved": device.approved, "current": device.id == me.id, "created_at": iso(device.createdAt),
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
            return (200, ["approved": true])
        }
        if method == "DELETE", parts.first == "devices", parts.count == 2, let id = UUID(uuidString: parts.last!) {
            guard let device = devices[id], device.accountId == account.id else { return error(404, "not_found") }
            remove(device: device.id)
            return (204, [:])
        }
        return error(404, "not_found")
    }

    private func remove(device id: UUID) {
        devices[id] = nil
        tokens = tokens.filter { $0.value != id }
    }

    private func error(_ status: Int, _ code: String) -> (Int, Any) { (status, ["error": code, "message": code]) }

    private func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}
