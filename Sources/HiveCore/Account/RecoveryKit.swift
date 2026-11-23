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

    /// La prueba de que tenés el kit, para que el servidor apruebe la computadora y le dé la clave cifrada. El
    /// servidor guarda solo su SHA-256 (`proofHash`). No abre nada.
    public static func proof(secret: Data, accountId: UUID) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data(),
                               info: Data("havebee/v1/recovery-proof".utf8) + Vault.bytes(accountId), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
    }

    public static func proofHash(secret: Data, accountId: UUID) -> Data {
        Data(SHA256.hash(data: proof(secret: secret, accountId: accountId)))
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

    /// Cuántos grupos de 4 tiene el código.
    public static let groupCount = 7

    /// Si `text` es el grupo `index` (desde 1) del código: para comprobar que lo guardaste. Acepta
    /// minúsculas y las letras que se confunden (O por 0, I y L por 1).
    public static func matches(_ text: String, group index: Int, of code: String) -> Bool {
        let groups = Crockford32.normalized(code).chunked(4)
        guard groups.indices.contains(index - 1) else { return false }
        return Crockford32.normalized(text) == groups[index - 1]
    }

    /// 10 bits del SHA-256 del secreto, en 2 caracteres.
    static func check(_ secret: Data) -> String {
        let hash = [UInt8](SHA256.hash(data: Data("havebee/v1/recovery-check".utf8) + secret))
        let bits = Int(hash[0]) << 2 | Int(hash[1]) >> 6
        return String(decoding: [Crockford32.alphabet[bits >> 5], Crockford32.alphabet[bits & 31]], as: UTF8.self)
    }
}

private extension String {
    /// En pedazos de `size` caracteres.
    func chunked(_ size: Int) -> [String] {
        stride(from: 0, to: count, by: size).map { start in
            let from = index(startIndex, offsetBy: start)
            return String(self[from..<(index(from, offsetBy: size, limitedBy: endIndex) ?? endIndex)])
        }
    }
}
