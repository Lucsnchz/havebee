import CryptoKit
import Foundation

/// Sumar una computadora a la cuenta. La nueva muestra un código de 80 bits al azar que nunca pasa por el
/// servidor; lo escribís en una que ya está en la cuenta. Con ese código:
/// - la que ya estaba comprueba que la clave pública que le llegó es la de la nueva;
/// - la nueva comprueba que la clave de la cuenta viene de la que ya estaba.
///
/// Si el servidor cambiara la clave pública o la aprobación, no tendría el código y no pasaría ninguna de las dos.
/// La clave de la cuenta viaja cifrada con HPKE (RFC 9180, X25519, HKDF-SHA256, AES-256-GCM).
public enum DevicePairing {
    static let secretSize = 10

    static var suite: HPKE.Ciphersuite { HPKE.Ciphersuite(kem: .Curve25519_HKDF_SHA256, kdf: .HKDF_SHA256, aead: .AES_GCM_256) }

    /// Lo que la nueva manda al servidor para que lo vea la otra.
    public struct Request: Codable, Equatable, Sendable {
        public let id: UUID
        public let publicKey: Data
        public let tag: Data
    }

    /// Lo que la otra devuelve: la clave de la cuenta cifrada para la nueva.
    public struct Approval: Codable, Equatable, Sendable {
        public let id: UUID
        public let encapsulatedKey: Data
        public let ciphertext: Data
        public let tag: Data
    }

    /// Lo que la nueva guarda mientras espera. Nunca sale de ella.
    public struct Pending: Codable, Equatable, Sendable {
        public let accountId: UUID
        public let request: Request
        public let privateKey: Data
        public let secret: Data

        /// El código que se muestra en la pantalla de la nueva: `K7Q2-M9XD-4FTR-8WPH`.
        public var code: String { Crockford32.grouped(Crockford32.encode(secret)) }
    }

    /// En la computadora nueva: crea su par de claves y el código.
    public static func start(accountId: UUID, id: UUID = UUID()) -> Pending {
        start(accountId: accountId, id: id, privateKey: Curve25519.KeyAgreement.PrivateKey(), secret: Vault.random(secretSize))
    }

    static func start(accountId: UUID, id: UUID, privateKey: Curve25519.KeyAgreement.PrivateKey, secret: Data) -> Pending {
        let publicKey = privateKey.publicKey.rawRepresentation
        let tag = mac(secret: secret, label: "request", accountId: accountId, id: id, fields: [publicKey])
        return Pending(accountId: accountId, request: Request(id: id, publicKey: publicKey, tag: tag),
                       privateKey: privateKey.rawRepresentation, secret: secret)
    }

    /// En una computadora que ya está en la cuenta, con el código que escribiste. Falla con `.wrongCode`
    /// si el código no es el de la nueva o si la clave pública no es la que la nueva mandó.
    public static func approve(_ request: Request, code: String, accountId: UUID, key: AccountKey) throws -> Approval {
        guard let secret = Crockford32.decode(code, bytes: secretSize), request.publicKey.count == 32,
              valid(request.tag, secret: secret, label: "request", accountId: accountId, id: request.id, fields: [request.publicKey]),
              let recipient = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: request.publicKey) else {
            throw VaultError.wrongCode
        }
        var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: suite, info: info(accountId: accountId, request: request))
        let ciphertext = try sender.seal(key.bytes)
        let encapsulatedKey = sender.encapsulatedKey
        let tag = mac(secret: secret, label: "approval", accountId: accountId, id: request.id,
                      fields: [request.publicKey, encapsulatedKey, ciphertext])
        return Approval(id: request.id, encapsulatedKey: encapsulatedKey, ciphertext: ciphertext, tag: tag)
    }

    /// En la nueva: comprueba que la aprobación viene de quien escribió el código y saca la clave de la cuenta.
    public static func accept(_ approval: Approval, pending: Pending) throws -> AccountKey {
        let request = pending.request
        guard approval.id == request.id,
              valid(approval.tag, secret: pending.secret, label: "approval", accountId: pending.accountId, id: request.id,
                    fields: [request.publicKey, approval.encapsulatedKey, approval.ciphertext]) else {
            throw VaultError.tampered
        }
        do {
            let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: pending.privateKey)
            var recipient = try HPKE.Recipient(privateKey: privateKey, ciphersuite: suite,
                                               info: info(accountId: pending.accountId, request: request),
                                               encapsulatedKey: approval.encapsulatedKey)
            guard let key = AccountKey(bytes: try recipient.open(approval.ciphertext)) else { throw VaultError.tampered }
            return key
        } catch {
            throw VaultError.tampered
        }
    }

    // MARK: - Por dentro

    static func info(accountId: UUID, request: Request) -> Data {
        Data("havebee/v1/pair".utf8) + Vault.bytes(accountId) + Vault.bytes(request.id) + request.publicKey
    }

    static func macKey(secret: Data, accountId: UUID, id: UUID) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data(),
                               info: Data("havebee/v1/pair".utf8) + Vault.bytes(accountId) + Vault.bytes(id), outputByteCount: 32)
    }

    /// Cada campo va con su largo adelante, para que no se puedan correr bytes de uno a otro.
    static func message(label: String, fields: [Data]) -> Data {
        fields.reduce(Data("havebee/v1/pair-\(label)".utf8)) { $0 + Vault.bigEndian(UInt32($1.count)) + $1 }
    }

    static func mac(secret: Data, label: String, accountId: UUID, id: UUID, fields: [Data]) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: message(label: label, fields: fields),
                                             using: macKey(secret: secret, accountId: accountId, id: id)))
    }

    static func valid(_ tag: Data, secret: Data, label: String, accountId: UUID, id: UUID, fields: [Data]) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: message(label: label, fields: fields),
                                               using: macKey(secret: secret, accountId: accountId, id: id))
    }
}
