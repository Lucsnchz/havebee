import Compression
import CryptoKit
import Foundation
import Security

/// La clave de la cuenta: 256 bits al azar que se crean en la primera computadora. Todo lo que se guarda en
/// el servidor se cifra con claves que salen de esta, y ella nunca sale sin cifrar.
public struct AccountKey: Sendable, Equatable {
    public let bytes: Data

    public init?(bytes: Data) {
        guard bytes.count == 32 else { return nil }
        self.bytes = bytes
    }

    public static func generate() -> AccountKey { AccountKey(bytes: Vault.random(32))! }

    /// La prueba de que esta computadora tiene la clave de la cuenta, sin mostrarla. El servidor guarda solo
    /// su SHA-256 (`serverProofHash`) y deja escribir únicamente a las computadoras que la mandan. No abre nada.
    public var serverProof: Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: symmetric, salt: Data(), info: Data("havebee/v1/server-proof".utf8),
                               outputByteCount: 32).withUnsafeBytes { Data($0) }
    }

    public var serverProofHash: Data { Data(SHA256.hash(data: serverProof)) }

    var symmetric: SymmetricKey { SymmetricKey(data: bytes) }
}

/// El nombre de cada computadora («Mac de la oficina»), cifrado: el servidor lo guarda sin poder leerlo.
public enum DeviceLabel {
    public static func seal(_ name: String, device: UUID, key: AccountKey) throws -> Data {
        try seal(name, device: device, key: key, random: Vault.random)
    }

    static func seal(_ name: String, device: UUID, key: AccountKey, random: (Int) -> Data) throws -> Data {
        try Vault.seal(Data(name.utf8), kind: .device, secret: key.symmetric, context: Vault.bytes(device), random: random)
    }

    public static func open(_ blob: Data, device: UUID, key: AccountKey) throws -> String {
        let data = try Vault.open(blob, kind: .device, secret: key.symmetric, context: Vault.bytes(device))
        guard let name = String(data: data, encoding: .utf8) else { throw VaultError.malformed }
        return name
    }
}

/// Por qué no se pudo abrir algo de la cuenta. Ninguno dice nada del contenido.
public enum VaultError: Error, Equatable, Sendable {
    /// No tiene el formato de Havebee.
    case malformed
    /// Es de una versión de Havebee más nueva que esta.
    case unsupportedVersion
    /// No abre: lo cambiaron, es de otro objeto o de otra cuenta.
    case tampered
    /// El servidor devolvió algo más viejo que lo que esta computadora ya vio.
    case rollback
    /// Faltan partes, sobran o no son las que dice el head.
    case incomplete
    /// El código no es el que muestra la otra computadora, o el kit no es de esta cuenta.
    case wrongCode
}

/// El formato de todo lo que se cifra con la clave de la cuenta (versión 1). Ver `docs/protocolo-cuenta.md`.
///
/// ```
/// "HB" · versión (1) · tipo (1) · sal (32) · nonce (12) · cifrado · tag (16)
/// ```
/// La clave de cada paquete sale de HKDF-SHA256 con la sal, así ninguna se usa dos veces. El encabezado
/// y el contexto (de qué objeto y qué parte es) van autenticados: no se puede mover un paquete de lugar.
enum Vault {
    static let magic = Data("HB".utf8)
    static let version: UInt8 = 1
    static let saltSize = 32
    static let nonceSize = 12
    static let tagSize = 16
    static let headerSize = 4 + saltSize + nonceSize

    enum Kind: UInt8 {
        case part = 1, head = 2, recovery = 3, device = 4

        var info: Data {
            switch self {
            case .part: Data("havebee/v1/part".utf8)
            case .head: Data("havebee/v1/head".utf8)
            case .recovery: Data("havebee/v1/recovery".utf8)
            case .device: Data("havebee/v1/device".utf8)
            }
        }
    }

    /// Bytes al azar del generador del sistema.
    static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "No hay bytes al azar del sistema")
        return Data(bytes)
    }

    static func seal(_ plaintext: Data, kind: Kind, secret: SymmetricKey, context: Data,
                     random: (Int) -> Data = Vault.random) throws -> Data {
        let header = magic + [version, kind.rawValue]
        let salt = random(saltSize)
        let nonce = random(nonceSize)
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: salt, info: kind.info, outputByteCount: 32)
        let box = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: header + context)
        return header + salt + nonce + box.ciphertext + box.tag
    }

    static func open(_ blob: Data, kind: Kind, secret: SymmetricKey, context: Data) throws -> Data {
        let bytes = [UInt8](blob)
        guard bytes.count >= headerSize + tagSize, bytes[0] == magic[0], bytes[1] == magic[1] else { throw VaultError.malformed }
        guard bytes[2] == version else { throw VaultError.unsupportedVersion }
        guard bytes[3] == kind.rawValue else { throw VaultError.malformed }
        let salt = Data(bytes[4..<(4 + saltSize)])
        let nonce = Data(bytes[(4 + saltSize)..<headerSize])
        let ciphertext = Data(bytes[headerSize..<(bytes.count - tagSize)])
        let tag = Data(bytes[(bytes.count - tagSize)...])
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: salt, info: kind.info, outputByteCount: 32)
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box, using: key, authenticating: Data(bytes[0..<4]) + context)
        } catch {
            throw VaultError.tampered
        }
    }

    static func bytes(_ id: UUID) -> Data { withUnsafeBytes(of: id.uuid) { Data($0) } }

    static func bigEndian(_ value: UInt64) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }

    static func bigEndian(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    static func unhex(_ text: String) -> Data? {
        let digits = Array(text.utf8)
        guard digits.count.isMultiple(of: 2) else { return nil }
        var out = Data(capacity: digits.count / 2)
        for i in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(decoding: digits[i...(i + 1)], as: UTF8.self), radix: 16) else { return nil }
            out.append(byte)
        }
        return out
    }
}

/// DEFLATE crudo (RFC 1951): el mismo formato que lee cualquier plataforma, también Windows.
enum Deflate {
    /// Nil si no achica (por ejemplo, algo que ya venía comprimido).
    static func compress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var out = [UInt8](repeating: 0, count: data.count)
        let written = data.withUnsafeBytes { source in
            out.withUnsafeMutableBufferPointer { destination in
                compression_encode_buffer(destination.baseAddress!, destination.count,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0, written < data.count else { return nil }
        return Data(out[0..<written])
    }

    /// Exactamente `size` bytes, o nil: así un paquete no puede inflarse más de lo que dice.
    static func decompress(_ data: Data, size: Int) -> Data? {
        guard size > 0, !data.isEmpty else { return nil }
        var out = [UInt8](repeating: 0, count: size + 1)
        let written = data.withUnsafeBytes { source in
            out.withUnsafeMutableBufferPointer { destination in
                compression_decode_buffer(destination.baseAddress!, destination.count,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { return nil }
        return Data(out[0..<size])
    }
}
