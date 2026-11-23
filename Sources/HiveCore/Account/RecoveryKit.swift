import CryptoKit
import Foundation

/// El kit de recuperación: 128 bits al azar para entrar a tus datos si no tenés ninguna otra computadora a
/// mano. El servidor guarda la clave de la cuenta cifrada con una clave que sale del kit. Como el kit es
/// al azar y largo, no se puede adivinar; si lo perdés junto con tus computadoras, nadie puede abrir nada.
///
/// Se muestra en 7 grupos de 4: 26 caracteres del secreto y 2 de control, que avisan si está mal escrito.
public enum RecoveryKit {
    static let secretSize = 16

    public static func generate() -> (secret: Data, code: String) {
        let secret = Vault.random(secretSize)
        return (secret, code(for: secret))
    }

    public static func code(for secret: Data) -> String {
        Crockford32.grouped(Crockford32.encode(secret) + check(secret))
    }

    /// El secreto del kit, o nil si el código está mal escrito.
    public static func secret(from code: String) -> Data? {
        let text = Crockford32.normalized(code)
        guard text.count == 28, let secret = Crockford32.decode(String(text.prefix(26)), bytes: secretSize),
              String(text.suffix(2)) == check(secret) else { return nil }
        return secret
    }

    /// La clave de la cuenta cifrada con el kit, para guardar en el servidor.
    public static func wrap(_ key: AccountKey, secret: Data, accountId: UUID) throws -> Data {
        try wrap(key, secret: secret, accountId: accountId, random: Vault.random)
    }

    static func wrap(_ key: AccountKey, secret: Data, accountId: UUID, random: (Int) -> Data) throws -> Data {
        try Vault.seal(key.bytes, kind: .recovery, secret: SymmetricKey(data: secret), context: Vault.bytes(accountId), random: random)
    }

    /// Falla con `.wrongCode` si el código está mal escrito o no es el kit de esta cuenta.
    public static func unwrap(_ blob: Data, code: String, accountId: UUID) throws -> AccountKey {
        guard let secret = secret(from: code),
              let bytes = try? Vault.open(blob, kind: .recovery, secret: SymmetricKey(data: secret), context: Vault.bytes(accountId)),
              let key = AccountKey(bytes: bytes) else {
            throw VaultError.wrongCode
        }
        return key
    }

    /// 10 bits del SHA-256 del secreto, en 2 caracteres.
    static func check(_ secret: Data) -> String {
        let hash = [UInt8](SHA256.hash(data: Data("havebee/v1/recovery-check".utf8) + secret))
        let bits = Int(hash[0]) << 2 | Int(hash[1]) >> 6
        return String(decoding: [Crockford32.alphabet[bits >> 5], Crockford32.alphabet[bits & 31]], as: UTF8.self)
    }
}
