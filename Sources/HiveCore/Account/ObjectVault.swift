import CryptoKit
import Foundation

/// Lo que dice el head de un objeto, cifrado: qué generación es, cuántas partes tiene y la cadena que las
/// une. Con esto la app comprueba que el servidor le dio todas las partes, en orden, y no una versión vieja.
public struct ObjectHead: Codable, Equatable, Sendable {
    public var v = 1
    /// El id del objeto, en minúsculas.
    public let object: String
    /// Sube con cada reemplazo entero. Las partes de otra generación no abren en esta.
    public let generation: UInt64
    public let parts: Int
    /// SHA-256 encadenado de las partes cifradas, en hexadecimal.
    public let chain: String
    /// Sube con cada escritura. La app recuerda el más alto que vio y rechaza uno menor.
    public let clock: UInt64
    /// Bytes del contenido sin cifrar ni comprimir.
    public let size: Int
    /// Datos de la app sobre el objeto (qué es, de qué sesión). Van cifrados como todo el head.
    public let meta: [String: String]
}

/// Lo que hay que subir después de una escritura: el head nuevo y las partes nuevas, que van desde `firstPart`.
public struct SealedWrite: Sendable {
    public let head: Data
    public let parts: [Data]
    public let firstPart: Int
    public let state: ObjectHead
}

/// Los objetos que se guardan en la cuenta: contenido partido en partes de hasta 4 MB, cada una comprimida
/// y cifrada por separado, más un head cifrado que las describe. El historial y las conversaciones crecen
/// por el final, así que se agregan partes sin volver a subir las anteriores.
public enum ObjectVault {
    public static let partSize = 4 << 20
    /// 256 GB: más de lo que entra en una cuenta.
    static let maxParts = 1 << 16

    /// Contenido entero nuevo: una generación nueva que reemplaza todas las partes.
    public static func replace(_ content: Data, object: UUID, after previous: ObjectHead?, meta: [String: String] = [:],
                               key: AccountKey) throws -> SealedWrite {
        try replace(content, object: object, after: previous, meta: meta, key: key, random: Vault.random)
    }

    /// Agrega `content` al final, sin volver a subir las partes que ya están.
    public static func append(_ content: Data, to previous: ObjectHead, meta: [String: String]? = nil,
                              key: AccountKey) throws -> SealedWrite {
        try append(content, to: previous, meta: meta, key: key, random: Vault.random)
    }

    static func replace(_ content: Data, object: UUID, after previous: ObjectHead?, meta: [String: String],
                        key: AccountKey, random: (Int) -> Data) throws -> SealedWrite {
        let generation = (previous?.generation ?? 0) + 1
        return try write(content, object: object, generation: generation, firstPart: 0,
                         chain: chainStart(object, generation), clock: (previous?.clock ?? 0) + 1,
                         sizeBefore: 0, meta: meta, key: key, random: random)
    }

    static func append(_ content: Data, to previous: ObjectHead, meta: [String: String]?,
                       key: AccountKey, random: (Int) -> Data) throws -> SealedWrite {
        guard let object = UUID(uuidString: previous.object), let chain = Vault.unhex(previous.chain) else { throw VaultError.malformed }
        return try write(content, object: object, generation: previous.generation, firstPart: previous.parts, chain: chain,
                         clock: previous.clock + 1, sizeBefore: previous.size, meta: meta ?? previous.meta, key: key, random: random)
    }

    /// Abre el head del objeto. Con `last`, el último head que esta computadora vio de ese objeto,
    /// rechaza uno más viejo y uno distinto que diga ser el mismo.
    public static func openHead(_ blob: Data, object: UUID, last: ObjectHead?, key: AccountKey) throws -> ObjectHead {
        let json = try Vault.open(blob, kind: .head, secret: key.symmetric, context: Vault.bytes(object))
        guard let head = try? JSONDecoder().decode(ObjectHead.self, from: json) else { throw VaultError.malformed }
        guard head.v == 1 else { throw VaultError.unsupportedVersion }
        // Con topes: un número al máximo haría fallar la cuenta del próximo (`+ 1`).
        guard head.object == object.uuidString.lowercased(), (0...maxParts).contains(head.parts),
              (0...head.parts * partSize).contains(head.size), head.generation < 1 << 53, head.clock < 1 << 53 else {
            throw VaultError.tampered
        }
        if let last {
            if head.clock < last.clock || head.generation < last.generation { throw VaultError.rollback }
            if head.clock == last.clock, head != last { throw VaultError.tampered }
            if head.generation == last.generation, head.parts < last.parts { throw VaultError.rollback }
        }
        return head
    }

    /// Abre las partes y comprueba que sean exactamente las que dice `head`. Con `known`, un head de la
    /// misma generación del que ya tenés las partes, se pasan solo las nuevas y devuelve lo agregado.
    public static func openParts(_ parts: [Data], head: ObjectHead, after known: ObjectHead? = nil, key: AccountKey) throws -> Data {
        guard let object = UUID(uuidString: head.object) else { throw VaultError.malformed }
        var start = 0
        var chain = chainStart(object, head.generation)
        var sizeBefore = 0
        if let known, known.generation == head.generation, known.object == head.object, known.parts <= head.parts {
            guard let knownChain = Vault.unhex(known.chain) else { throw VaultError.malformed }
            start = known.parts
            chain = knownChain
            sizeBefore = known.size
        }
        guard parts.count == head.parts - start else { throw VaultError.incomplete }
        var content = Data()
        for (offset, blob) in parts.enumerated() {
            let payload = try Vault.open(blob, kind: .part, secret: key.symmetric,
                                         context: partContext(object, head.generation, start + offset))
            content.append(try PartPayload.decode(payload))
            chain = extend(chain, with: blob)
        }
        guard Vault.hex(chain) == head.chain, sizeBefore + content.count == head.size else { throw VaultError.incomplete }
        return content
    }

    // MARK: - Por dentro

    static func write(_ content: Data, object: UUID, generation: UInt64, firstPart: Int, chain start: Data, clock: UInt64,
                      sizeBefore: Int, meta: [String: String], key: AccountKey, random: (Int) -> Data) throws -> SealedWrite {
        var chain = start
        var parts: [Data] = []
        // Un pedazo de otro Data no empieza en el índice 0.
        var offset = content.startIndex
        while offset < content.endIndex {
            let end = min(offset + partSize, content.endIndex)
            let payload = PartPayload.encode(content.subdata(in: offset..<end))
            let blob = try Vault.seal(payload, kind: .part, secret: key.symmetric,
                                      context: partContext(object, generation, firstPart + parts.count), random: random)
            parts.append(blob)
            chain = extend(chain, with: blob)
            offset = end
        }
        let state = ObjectHead(object: object.uuidString.lowercased(), generation: generation, parts: firstPart + parts.count,
                               chain: Vault.hex(chain), clock: clock, size: sizeBefore + content.count, meta: meta)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let head = try Vault.seal(try encoder.encode(state), kind: .head, secret: key.symmetric,
                                  context: Vault.bytes(object), random: random)
        return SealedWrite(head: head, parts: parts, firstPart: firstPart, state: state)
    }

    /// Cada parte se autentica con su objeto, su generación y su número: no se puede mover de lugar.
    static func partContext(_ object: UUID, _ generation: UInt64, _ index: Int) -> Data {
        Vault.bytes(object) + Vault.bigEndian(generation) + Vault.bigEndian(UInt64(index))
    }

    static func chainStart(_ object: UUID, _ generation: UInt64) -> Data {
        Data(SHA256.hash(data: Data("havebee/v1/chain".utf8) + Vault.bytes(object) + Vault.bigEndian(generation)))
    }

    static func extend(_ chain: Data, with blob: Data) -> Data {
        Data(SHA256.hash(data: chain + Data(SHA256.hash(data: blob))))
    }
}

/// Lo que va adentro de cada parte cifrada: `tipo (1) · tamaño sin comprimir (4) · datos`. El tipo es 0 sin
/// comprimir y 1 con DEFLATE crudo.
enum PartPayload {
    static func encode(_ chunk: Data) -> Data {
        let size = Vault.bigEndian(UInt32(chunk.count))
        if let packed = Deflate.compress(chunk) { return Data([1]) + size + packed }
        return Data([0]) + size + chunk
    }

    static func decode(_ payload: Data) throws -> Data {
        let bytes = [UInt8](payload)
        guard bytes.count >= 5 else { throw VaultError.malformed }
        let size = Int(bytes[1]) << 24 | Int(bytes[2]) << 16 | Int(bytes[3]) << 8 | Int(bytes[4])
        guard size <= ObjectVault.partSize else { throw VaultError.malformed }
        let rest = Data(bytes[5...])
        switch bytes[0] {
        case 0:
            guard rest.count == size else { throw VaultError.malformed }
            return rest
        case 1:
            guard let content = Deflate.decompress(rest, size: size) else { throw VaultError.malformed }
            return content
        default:
            throw VaultError.malformed
        }
    }
}
