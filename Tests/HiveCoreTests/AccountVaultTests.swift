import CryptoKit
import Foundation
import Testing
@testable import HiveCore

/// Bytes "al azar" fijos, para los ejemplos de prueba: cada pedido sigue desde donde quedó el anterior.
final class FixedBytes: @unchecked Sendable {
    var next: UInt8
    init(from start: UInt8) { next = start }
    func take(_ count: Int) -> Data {
        let bytes = Data((0..<count).map { UInt8(truncatingIfNeeded: Int(next) + $0) })
        next &+= UInt8(truncatingIfNeeded: count)
        return bytes
    }
}

func bytes(_ range: ClosedRange<UInt8>) -> Data { Data(range) }

@Suite("Cuenta: códigos para escribir a mano")
struct Crockford32Tests {
    @Test("Ida y vuelta con los tamaños que se usan (10 y 16 bytes)", arguments: [10, 16, 1, 5, 32])
    func roundTrip(size: Int) throws {
        let data = Vault.random(size)
        let text = Crockford32.encode(data)
        #expect(text.count == (size * 8 + 4) / 5)
        #expect(Crockford32.decode(text, bytes: size) == data)
    }

    @Test("Se lee igual en minúsculas, con guiones o espacios, y con O, I y L en vez de 0 y 1")
    func forgiving() {
        #expect(Crockford32.encode(Data([0xFF])) == "ZW")
        #expect(Crockford32.decode("zw", bytes: 1) == Data([0xFF]))
        let code = Crockford32.encode(Data([0x00, 0x42, 0x10, 0x84, 0x21]))
        #expect(code == "01111111")
        #expect(Crockford32.decode("o1il-iLiI", bytes: 5) == Data([0x00, 0x42, 0x10, 0x84, 0x21]))
        #expect(Crockford32.grouped("K7Q2M9XD4FTR8WPH") == "K7Q2-M9XD-4FTR-8WPH")
    }

    @Test("Rechaza la U, los caracteres de afuera, el largo equivocado y el relleno distinto de cero")
    func strict() {
        #expect(Crockford32.decode("ZU", bytes: 1) == nil)
        #expect(Crockford32.decode("Z!", bytes: 1) == nil)
        #expect(Crockford32.decode("ZWZ", bytes: 1) == nil)
        #expect(Crockford32.decode("ZZ", bytes: 1) == nil)
    }
}

@Suite("Cuenta: paquetes cifrados")
struct SealedBoxTests {
    let key = AccountKey.generate()
    let context = Data("objeto-1".utf8)

    func seal(_ text: String = "hola") throws -> Data {
        try Vault.seal(Data(text.utf8), kind: .part, secret: key.symmetric, context: context)
    }

    @Test("Ida y vuelta; cada paquete usa sal y nonce nuevos")
    func roundTrip() throws {
        let a = try seal(), b = try seal()
        #expect(a != b)
        #expect(try Vault.open(a, kind: .part, secret: key.symmetric, context: context) == Data("hola".utf8))
    }

    @Test("Cambiar cualquier byte lo deja sin abrir", arguments: [0, 1, 2, 3, 10, 40, 50, -1])
    func anyByte(position: Int) throws {
        var blob = try seal()
        let index = position < 0 ? blob.count + position : position
        blob[index] ^= 0x01
        #expect(throws: VaultError.self) { try Vault.open(blob, kind: .part, secret: key.symmetric, context: context) }
    }

    @Test("No abre con otro contexto, otro tipo, otra clave, cortado o de una versión más nueva")
    func refusals() throws {
        let blob = try seal()
        #expect(throws: VaultError.tampered) { try Vault.open(blob, kind: .part, secret: key.symmetric, context: Data("objeto-2".utf8)) }
        #expect(throws: VaultError.malformed) { try Vault.open(blob, kind: .head, secret: key.symmetric, context: context) }
        #expect(throws: VaultError.tampered) { try Vault.open(blob, kind: .part, secret: AccountKey.generate().symmetric, context: context) }
        #expect(throws: VaultError.malformed) { try Vault.open(blob.prefix(40), kind: .part, secret: key.symmetric, context: context) }
        var newer = blob
        newer[2] = 2
        #expect(throws: VaultError.unsupportedVersion) { try Vault.open(newer, kind: .part, secret: key.symmetric, context: context) }
    }
}

@Suite("Cuenta: objetos por partes")
struct ObjectVaultTests {
    let key = AccountKey.generate()
    let object = UUID()

    /// Texto que se comprime bien, como una conversación, y bytes al azar que no.
    static let conversation = Data((0..<160_000).map { "{\"type\":\"assistant\",\"línea\":\($0)}\n" }.joined().utf8)
    static let noise = Vault.random(5 << 20)

    @Test("Ida y vuelta con varias partes, comprimibles y no")
    func roundTrip() throws {
        let content = Self.conversation + Self.noise
        let write = try ObjectVault.replace(content, object: object, after: nil, meta: ["kind": "conversation"], key: key)
        #expect(write.parts.count == (content.count + ObjectVault.partSize - 1) / ObjectVault.partSize)
        #expect(write.state.generation == 1 && write.state.clock == 1 && write.state.size == content.count)
        let head = try ObjectVault.openHead(write.head, object: object, last: nil, key: key)
        #expect(head == write.state)
        #expect(head.meta == ["kind": "conversation"])
        #expect(try ObjectVault.openParts(write.parts, head: head, key: key) == content)
        // La conversación comprimida ocupa mucho menos.
        #expect(write.parts[0].count < ObjectVault.partSize / 4)
    }

    @Test("Un pedazo de otro contenido se corta bien en partes")
    func slice() throws {
        let content = Self.noise.dropFirst(1000).prefix(4 << 20 + 10)
        #expect(content.startIndex != 0)
        let write = try ObjectVault.replace(content, object: object, after: nil, key: key)
        #expect(write.parts.count == 2)
        #expect(try ObjectVault.openParts(write.parts, head: write.state, key: key) == Data(content))
    }

    @Test("Vacío: sin partes")
    func empty() throws {
        let write = try ObjectVault.replace(Data(), object: object, after: nil, key: key)
        #expect(write.parts.isEmpty)
        #expect(try ObjectVault.openParts([], head: write.state, key: key).isEmpty)
    }

    @Test("Agregar al final sube solo lo nuevo, y se puede leer solo lo nuevo o todo")
    func append() throws {
        let first = try ObjectVault.replace(Data("uno\n".utf8), object: object, after: nil, key: key)
        let second = try ObjectVault.append(Data("dos\n".utf8), to: first.state, key: key)
        #expect(second.firstPart == 1 && second.parts.count == 1)
        #expect(second.state.parts == 2 && second.state.clock == 2 && second.state.generation == 1)
        let head = try ObjectVault.openHead(second.head, object: object, last: first.state, key: key)
        #expect(try ObjectVault.openParts(second.parts, head: head, after: first.state, key: key) == Data("dos\n".utf8))
        #expect(try ObjectVault.openParts(first.parts + second.parts, head: head, key: key) == Data("uno\ndos\n".utf8))
    }

    @Test("Partes cambiadas, en otro orden, de menos o de más: no se aceptan")
    func reorderedOrMissing() throws {
        let write = try ObjectVault.replace(Self.conversation + Self.noise, object: object, after: nil, key: key)
        var parts = write.parts
        parts.swapAt(0, 1)
        #expect(throws: VaultError.tampered) { try ObjectVault.openParts(parts, head: write.state, key: key) }
        #expect(throws: VaultError.incomplete) { try ObjectVault.openParts(Array(write.parts.dropLast()), head: write.state, key: key) }
        #expect(throws: VaultError.incomplete) { try ObjectVault.openParts(write.parts + [write.parts[0]], head: write.state, key: key) }
        var changed = write.parts
        changed[1][100] ^= 0x01
        #expect(throws: VaultError.tampered) { try ObjectVault.openParts(changed, head: write.state, key: key) }
    }

    @Test("Una parte de otro objeto o de una generación anterior no abre")
    func foreignPart() throws {
        let mine = try ObjectVault.replace(Data("mío".utf8), object: object, after: nil, key: key)
        let other = try ObjectVault.replace(Data("ajeno".utf8), object: UUID(), after: nil, key: key)
        #expect(throws: VaultError.tampered) { try ObjectVault.openParts(other.parts, head: mine.state, key: key) }
        let newer = try ObjectVault.replace(Data("nuevo".utf8), object: object, after: mine.state, key: key)
        #expect(newer.state.generation == 2)
        #expect(throws: VaultError.tampered) { try ObjectVault.openParts(mine.parts, head: newer.state, key: key) }
    }

    @Test("Dos escrituras desde el mismo head (un reintento): la parte que no es la del head no pasa")
    func retriedWrite() throws {
        let base = try ObjectVault.replace(Data("base\n".utf8), object: object, after: nil, key: key)
        let a = try ObjectVault.append(Data("a\n".utf8), to: base.state, key: key)
        let b = try ObjectVault.append(Data("b\n".utf8), to: base.state, key: key)
        #expect(throws: VaultError.incomplete) { try ObjectVault.openParts(b.parts, head: a.state, after: base.state, key: key) }
    }

    @Test("El head: rechaza uno más viejo, uno distinto con el mismo reloj, uno de otro objeto o de otra cuenta")
    func headChecks() throws {
        let first = try ObjectVault.replace(Data("uno".utf8), object: object, after: nil, key: key)
        let second = try ObjectVault.append(Data("dos".utf8), to: first.state, key: key)
        #expect(throws: VaultError.rollback) { try ObjectVault.openHead(first.head, object: object, last: second.state, key: key) }
        let fork = try ObjectVault.append(Data("otro".utf8), to: first.state, key: key)
        #expect(throws: VaultError.tampered) { try ObjectVault.openHead(fork.head, object: object, last: second.state, key: key) }
        #expect(try ObjectVault.openHead(second.head, object: object, last: second.state, key: key) == second.state)
        #expect(throws: VaultError.tampered) { try ObjectVault.openHead(second.head, object: UUID(), last: nil, key: key) }
        #expect(throws: VaultError.tampered) { try ObjectVault.openHead(second.head, object: object, last: nil, key: AccountKey.generate()) }
    }

    @Test("Una parte que dice inflarse más de lo que pesa no se acepta")
    func inflatedPart() throws {
        let packed = PartPayload.encode(Self.conversation.prefix(100_000))
        #expect(packed[0] == 1)
        var lying = packed
        lying[4] = lying[4] &- 1
        #expect(throws: VaultError.malformed) { try PartPayload.decode(lying) }
        #expect(try PartPayload.decode(packed) == Self.conversation.prefix(100_000))
    }
}

@Suite("Cuenta: sumar una computadora")
struct DevicePairingTests {
    let accountId = UUID()
    let key = AccountKey.generate()

    @Test("Con el código correcto, la nueva recibe la clave de la cuenta")
    func pairs() throws {
        let pending = DevicePairing.start(accountId: accountId)
        #expect(pending.code.count == 19)
        let approval = try DevicePairing.approve(pending.request, code: pending.code, accountId: accountId, key: key)
        #expect(try DevicePairing.accept(approval, pending: pending) == key)
    }

    @Test("El código se puede escribir en minúsculas y sin guiones")
    func typedLoosely() throws {
        let pending = DevicePairing.start(accountId: accountId)
        let typed = pending.code.lowercased().replacingOccurrences(of: "-", with: " ")
        let approval = try DevicePairing.approve(pending.request, code: typed, accountId: accountId, key: key)
        #expect(try DevicePairing.accept(approval, pending: pending) == key)
    }

    @Test("Un código equivocado no aprueba")
    func wrongCode() {
        let pending = DevicePairing.start(accountId: accountId)
        let other = DevicePairing.start(accountId: accountId)
        #expect(throws: VaultError.wrongCode) {
            try DevicePairing.approve(pending.request, code: other.code, accountId: accountId, key: key)
        }
        #expect(throws: VaultError.wrongCode) {
            try DevicePairing.approve(pending.request, code: "no es un código", accountId: accountId, key: key)
        }
    }

    @Test("Si el servidor cambia la clave pública por la suya, la que aprueba lo detecta")
    func swappedPublicKey() {
        let pending = DevicePairing.start(accountId: accountId)
        let attacker = Curve25519.KeyAgreement.PrivateKey()
        let forged = DevicePairing.Request(id: pending.request.id, publicKey: attacker.publicKey.rawRepresentation,
                                           tag: pending.request.tag)
        #expect(throws: VaultError.wrongCode) {
            try DevicePairing.approve(forged, code: pending.code, accountId: accountId, key: key)
        }
    }

    @Test("Si el servidor le manda a la nueva una clave de cuenta suya, la nueva lo detecta")
    func forgedApproval() throws {
        let pending = DevicePairing.start(accountId: accountId)
        let genuine = try DevicePairing.approve(pending.request, code: pending.code, accountId: accountId, key: key)
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: pending.request.publicKey)
        var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: DevicePairing.suite,
                                     info: DevicePairing.info(accountId: accountId, request: pending.request))
        let fake = DevicePairing.Approval(id: pending.request.id, encapsulatedKey: sender.encapsulatedKey,
                                          ciphertext: try sender.seal(AccountKey.generate().bytes), tag: genuine.tag)
        #expect(throws: VaultError.tampered) { try DevicePairing.accept(fake, pending: pending) }
    }

    @Test("La aprobación de un pedido no sirve para otro, ni para otra cuenta")
    func boundToRequest() throws {
        let first = DevicePairing.start(accountId: accountId)
        let second = DevicePairing.start(accountId: accountId)
        let approval = try DevicePairing.approve(first.request, code: first.code, accountId: accountId, key: key)
        #expect(throws: VaultError.tampered) { try DevicePairing.accept(approval, pending: second) }
        #expect(throws: VaultError.wrongCode) {
            try DevicePairing.approve(first.request, code: first.code, accountId: UUID(), key: key)
        }
    }
}

@Suite("Cuenta: kit de recuperación")
struct RecoveryKitTests {
    let accountId = UUID()
    let key = AccountKey.generate()

    @Test("7 grupos de 4, y con él se recupera la clave de la cuenta")
    func recovers() throws {
        let kit = RecoveryKit.generate()
        #expect(kit.code.split(separator: "-").map(\.count) == [4, 4, 4, 4, 4, 4, 4])
        let blob = try RecoveryKit.wrap(key, secret: kit.secret, accountId: accountId)
        #expect(try RecoveryKit.unwrap(blob, code: kit.code, accountId: accountId) == key)
        #expect(try RecoveryKit.unwrap(blob, code: kit.code.lowercased().replacingOccurrences(of: "-", with: ""), accountId: accountId) == key)
    }

    @Test("Mal escrito, de otro kit o de otra cuenta: no abre")
    func refusals() throws {
        let kit = RecoveryKit.generate()
        let blob = try RecoveryKit.wrap(key, secret: kit.secret, accountId: accountId)
        var typo = Array(kit.code)
        typo[0] = typo[0] == "A" ? "B" : "A"
        #expect(throws: VaultError.wrongCode) { try RecoveryKit.unwrap(blob, code: String(typo), accountId: accountId) }
        #expect(throws: VaultError.wrongCode) { try RecoveryKit.unwrap(blob, code: RecoveryKit.generate().code, accountId: accountId) }
        #expect(throws: VaultError.wrongCode) { try RecoveryKit.unwrap(blob, code: kit.code, accountId: UUID()) }
        #expect(throws: VaultError.wrongCode) { try RecoveryKit.unwrap(blob, code: String(kit.code.dropLast()), accountId: accountId) }
    }
}

/// Los ejemplos de `docs/protocolo-cuenta.md`. Si alguno cambia, cambió el formato: la app de Windows
/// y las versiones anteriores de Havebee dejarían de leer lo que se guarda.
@Suite("Cuenta: ejemplos de prueba del protocolo")
struct AccountVectorTests {
    static let key = AccountKey(bytes: bytes(0x00...0x1F))!
    static let object = UUID(uuidString: "00112233-4455-6677-8899-aabbccddeeff")!
    static let accountId = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    @Test("Objeto de una parte sin comprimir: partes y head")
    func object() throws {
        let random = FixedBytes(from: 0x20)
        let write = try ObjectVault.replace(Data("hola".utf8), object: Self.object, after: nil, meta: ["kind": "test"],
                                            key: Self.key, random: random.take)
        #expect(Vault.hex(write.parts[0]) == Vectors.part)
        #expect(write.state.chain == Vectors.chain)
        #expect(Vault.hex(write.head) == Vectors.head)
        let head = try ObjectVault.openHead(Vault.unhex(Vectors.head)!, object: Self.object, last: nil, key: Self.key)
        #expect(try ObjectVault.openParts([Vault.unhex(Vectors.part)!], head: head, key: Self.key) == Data("hola".utf8))
    }

    @Test("Parte comprimida con DEFLATE: se lee igual aunque otra plataforma comprima distinto")
    func deflatedPart() throws {
        let head = try ObjectVault.openHead(Vault.unhex(Vectors.deflatedHead)!, object: Self.object, last: nil, key: Self.key)
        let content = try ObjectVault.openParts([Vault.unhex(Vectors.deflatedPart)!], head: head, key: Self.key)
        #expect(content == Data(String(repeating: "havebee ", count: 64).utf8))
    }

    @Test("Kit de recuperación")
    func recovery() throws {
        let secret = bytes(0x80...0x8F)
        #expect(RecoveryKit.code(for: secret) == Vectors.recoveryCode)
        let blob = try RecoveryKit.wrap(Self.key, secret: secret, accountId: Self.accountId, random: FixedBytes(from: 0x90).take)
        #expect(Vault.hex(blob) == Vectors.recoveryWrap)
        #expect(try RecoveryKit.unwrap(Vault.unhex(Vectors.recoveryWrap)!, code: Vectors.recoveryCode, accountId: Self.accountId) == Self.key)
    }

    @Test("Prueba del kit para el servidor y nombre cifrado de una computadora")
    func proofAndLabel() throws {
        let secret = bytes(0x80...0x8F)
        #expect(Vault.hex(RecoveryKit.proof(secret: secret, accountId: Self.accountId)) == Vectors.recoveryProof)
        #expect(Vault.hex(RecoveryKit.proofHash(secret: secret, accountId: Self.accountId)) == Vectors.recoveryProofHash)
        #expect(RecoveryKit.proof(secret: secret, accountId: Self.object) != RecoveryKit.proof(secret: secret, accountId: Self.accountId))
        let label = try DeviceLabel.seal("Mac de prueba", device: Self.accountId, key: Self.key, random: FixedBytes(from: 0xD0).take)
        #expect(Vault.hex(label) == Vectors.deviceLabel)
        #expect(try DeviceLabel.open(label, device: Self.accountId, key: Self.key) == "Mac de prueba")
        #expect(throws: VaultError.tampered) { try DeviceLabel.open(label, device: Self.object, key: Self.key) }
    }

    @Test("Sumar una computadora: pedido y aprobación")
    func pairing() throws {
        let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes(0xA0...0xBF))
        let pending = DevicePairing.start(accountId: Self.accountId, id: Self.object, privateKey: privateKey, secret: bytes(0xC0...0xC9))
        #expect(pending.code == Vectors.pairingCode)
        #expect(Vault.hex(pending.request.publicKey) == Vectors.pairingPublicKey)
        #expect(Vault.hex(pending.request.tag) == Vectors.pairingRequestTag)
        let approval = DevicePairing.Approval(id: Self.object, encapsulatedKey: Vault.unhex(Vectors.approvalEncapsulatedKey)!,
                                              ciphertext: Vault.unhex(Vectors.approvalCiphertext)!, tag: Vault.unhex(Vectors.approvalTag)!)
        #expect(try DevicePairing.accept(approval, pending: pending) == Self.key)
    }
}

enum Vectors {
    static let part = "48420101202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b76c5b524da613aa924ddc2d9a23882cde3f688cb31ba007fb7"
    static let chain = "4a325e9fff4b87c9ef817d07fa15e16820d605e7f6c86764063e152ef2d67850"
    static let head = "484201024c4d4e4f505152535455565758595a5b5c5d5e5f606162636465666768696a6b6c6d6e6f7071727374757677d65b72b1cbd07a74d4294be384f48f930301edc90d3b3b13edcd5c915d3e2ce017b4c1d844f39c93fa81d7310d059a7fdb860e8d08dc062fc2fe90974a2b43debfbe7244c7d9d26025af9b22ca981e6f3f37c414fc3ece01fd53bcbe9a798f4252bfd4098a21540d6795ede3b9dac716c614c9ef4ea4671703086a2b12ac4eb7a801862bcf83017435fbb72d2bcc9e892c21f01bdbec22d00b703a3e2e21e2d814306036dc3f2dfd240e59ac59909209ee7beefdaf0081704216bcdc7a7bcda4c9d59dbf48329c9ccadd65f189389c7e851e0e722d"
    static let deflatedPart = "48420101202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b77c5b526dec21de90e2811d9589a705931249b059d1fc1836c028be39129ff162ad7a413"
    static let deflatedHead = "484201024c4d4e4f505152535455565758595a5b5c5d5e5f606162636465666768696a6b6c6d6e6f7071727374757677d65b72b1cbd07a74d42919ba83f183c70b56b89d006e3b13ba960f925c3d7db644b0c58942f5c991a888d06451029e7b8ed55fdf5f82072e97ae99901a281189baba2541c0dfdd6b22fd9b22ca981e6f3f37c414fc3ece01fd53bcbe9a798f4252bfd4098a21540d6795ede3b9dac716c614c9ef4ea4671703086a2b12ac4eb7a801862bcf83017435fbb72d2bcc9e892c21f01bdbec22d00b703a3e2e21e2d814306036dc3f2dfd240e59ac59909209ee7beefdaf0081704216bcdc7a7ad0b493d5d1ac0f4549baea87398ecec7bb514bc95a803254e5"
    static let recoveryCode = "G20R-50W4-GP38-F249-HA5R-S3CE-HWPM"
    static let recoveryWrap = "48420103909192939495969798999a9b9c9d9e9fa0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbc379ab076e54a3fa077a93960dcd7302f8f7b5c77926659e7ef55a89f9c22bebda940c33a3e54f4e6b925437da02efbc"
    static let pairingCode = "R30W-5GY4-RQ3C-FJ69"
    static let pairingPublicKey = "605a725d2a4adfeeb1a29e17edd621c1b7593ee8cdbc44ac6c4ab6e2f805d23c"
    static let pairingRequestTag = "535112e22ea75a585ffcfc82be3c324669f83cb98572a6a73f5f93efb87ce28a"
    static let approvalEncapsulatedKey = "4d1455d06bf45e6f04e9ebfadce035c534639339fddf322a0f921f0c43997158"
    static let approvalCiphertext = "0c24ebe909951f9543baeeeeb0cdd505fdf41819efef45c5b25bc5fc346944e79ebd0cc78f19b2aa24575bb805c23ee5"
    static let recoveryProof = "648844df800f1fa19cbf1b4b5958827afd2dd85606aaa683d5fb7c6783959a4a"
    static let recoveryProofHash = "882d9bc16eee2fe188f7e55378c5026271eb1652e026410fb4995ddce61a4bd8"
    static let deviceLabel = "48420104d0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbc429dc0434b45357d6bf295644b43026eb0b68c94d02ed9d45a9f57a0a"
    static let approvalTag = "b2b04dbf2668f598f67d0e4156930b2663079ca108ac6a8bae3bc568879986d1"
}

/// Genera los ejemplos una vez (`HAVEBEE_VECTORS=1 swift test --filter printVectors`).
@Test("Generar los ejemplos del protocolo", .enabled(if: ProcessInfo.processInfo.environment["HAVEBEE_VECTORS"] == "1"))
func printVectors() throws {
    let key = AccountVectorTests.key, object = AccountVectorTests.object, accountId = AccountVectorTests.accountId
    let write = try ObjectVault.replace(Data("hola".utf8), object: object, after: nil, meta: ["kind": "test"], key: key,
                                        random: FixedBytes(from: 0x20).take)
    let deflated = try ObjectVault.replace(Data(String(repeating: "havebee ", count: 64).utf8), object: object, after: nil,
                                           meta: ["kind": "test"], key: key, random: FixedBytes(from: 0x20).take)
    let secret = bytes(0x80...0x8F)
    let wrap = try RecoveryKit.wrap(key, secret: secret, accountId: accountId, random: FixedBytes(from: 0x90).take)
    let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes(0xA0...0xBF))
    let pending = DevicePairing.start(accountId: accountId, id: object, privateKey: privateKey, secret: bytes(0xC0...0xC9))
    let approval = try DevicePairing.approve(pending.request, code: pending.code, accountId: accountId, key: key)
    let lines = [
        ("part", Vault.hex(write.parts[0])), ("chain", write.state.chain), ("head", Vault.hex(write.head)),
        ("deflatedPart", Vault.hex(deflated.parts[0])), ("deflatedHead", Vault.hex(deflated.head)),
        ("recoveryCode", RecoveryKit.code(for: secret)), ("recoveryWrap", Vault.hex(wrap)),
        ("pairingCode", pending.code), ("pairingPublicKey", Vault.hex(pending.request.publicKey)),
        ("pairingRequestTag", Vault.hex(pending.request.tag)),
        ("approvalEncapsulatedKey", Vault.hex(approval.encapsulatedKey)), ("approvalCiphertext", Vault.hex(approval.ciphertext)),
        ("approvalTag", Vault.hex(approval.tag)),
        ("recoveryProof", Vault.hex(RecoveryKit.proof(secret: secret, accountId: accountId))),
        ("recoveryProofHash", Vault.hex(RecoveryKit.proofHash(secret: secret, accountId: accountId))),
        ("deviceLabel", Vault.hex(try DeviceLabel.seal("Mac de prueba", device: accountId, key: key, random: FixedBytes(from: 0xD0).take))),
    ]
    let text = lines.map { "    static let \($0.0) = \"\($0.1)\"" }.joined(separator: "\n")
    try text.write(toFile: ProcessInfo.processInfo.environment["HAVEBEE_VECTORS_OUT"] ?? "/dev/stdout", atomically: false, encoding: .utf8)
}
