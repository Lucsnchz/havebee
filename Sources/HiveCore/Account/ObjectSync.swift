import CryptoKit
import Foundation

/// Qué es cada objeto de la cuenta (`docs/specs/sincronizacion.md`, sección 4.1). Va solo dentro del
/// head cifrado: el servidor no lo ve.
public enum SyncKind: String, Codable, Sendable, CaseIterable {
    case settings, project, history, conversation, lease, transfer

    /// Lo más grande que se baja de cada uno: se junta en memoria antes de comprobarlo entero, así que uno mucho más
    /// grande que lo que Havebee escribe no se empieza a bajar.
    var maxBytes: Int {
        switch self {
        case .lease: 64 << 10
        case .settings: 1 << 20
        case .project: 32 << 20
        case .history: 512 << 20
        case .conversation: 1 << 30
        case .transfer: 2 << 30
        }
    }
}

/// El id de cada objeto sale de la clave de la cuenta y de qué es: todas las computadoras calculan el
/// mismo sin preguntar, y el servidor ve ids al azar (`docs/protocolo-cuenta.md`, sección 5.6).
public enum ObjectID {
    public static func derive(_ kind: SyncKind, _ ref: String, key: AccountKey) -> UUID {
        let idKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: key.symmetric, salt: Data(), info: Data("havebee/v1/object-id".utf8),
                                           outputByteCount: 32)
        let kindBytes = Data(kind.rawValue.utf8)
        let refBytes = Data(ref.utf8)
        let message = Vault.bigEndian(UInt32(kindBytes.count)) + kindBytes + Vault.bigEndian(UInt32(refBytes.count)) + refBytes
        let mac = Data(HMAC<SHA256>.authenticationCode(for: message, using: idKey))
        return mac.prefix(16).withUnsafeBytes { raw in
            UUID(uuid: raw.loadUnaligned(as: uuid_t.self))
        }
    }
}

/// Lo que esta computadora recuerda de cada objeto: el último head que comprobó (para rechazar uno
/// viejo), hasta dónde tiene el contenido y la versión del servidor para escribir sin pisar. No
/// guarda claves ni contenido.
public struct SyncLedger: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var kind: SyncKind
        public var ref: String
        /// La versión del servidor que corresponde a `seen` (0: no existe).
        public var version: Int
        /// El último head comprobado. Se conserva aunque el objeto se borre.
        public var seen: ObjectHead?
        /// El head hasta el que esta computadora tiene el contenido.
        public var have: ObjectHead?
        /// El servidor lo borró (solo los objetos que no se vuelven a crear, como los paquetes).
        public var destroyed: Bool
    }

    public var accountId: UUID
    /// Hasta dónde se leyó la lista de cambios del servidor.
    public var cursor: Int
    public var entries: [String: Entry]
    /// Los objetos cuya última versión no pasó la verificación, hasta que llegue una que sí.
    public var rejected: Set<String>?

    public init(accountId: UUID, cursor: Int = 0, entries: [String: Entry] = [:]) {
        self.accountId = accountId
        self.cursor = cursor
        self.entries = entries
    }
}

/// Un objeto que cambió en otra computadora.
public struct SyncChange: Equatable, Sendable {
    public let kind: SyncKind
    public let ref: String
    public let id: UUID
    /// Nil si el servidor lo borró del todo.
    public let head: ObjectHead?

    /// Se borró: una marca escrita por otra computadora, o el servidor lo sacó.
    public var isDeleted: Bool { head == nil || head?.meta[ObjectSync.deletedKey] == "1" }
}

/// Un objeto cuyo head no pasó la verificación: el servidor mandó algo viejo, de otro objeto o cambiado.
public struct SyncProblem: Equatable, Sendable {
    public let id: UUID
    public let error: VaultError
}

public enum SyncError: Error, Equatable, Sendable {
    /// Lo que se bajó no coincide con lo que dice el head.
    case tampered(UUID)
    /// Se pidió el contenido de un objeto que esta computadora no conoce.
    case unknown(UUID)
    /// Cambió en el servidor desde la última lectura: hay que leer los cambios y volver a pedirlo.
    case stale(UUID)
    /// Pasa del tope de su tipo (ver `SyncKind.maxBytes`).
    case tooBig
}

extension SyncError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .tooBig: String(localized: "Es demasiado grande para guardarlo en la cuenta.")
        case .tampered, .unknown, .stale: String(localized: "Lo que llegó de la cuenta no pasó la verificación de seguridad. No se usó.")
        }
    }
}

/// Sube y baja objetos cifrados de la cuenta (`docs/specs/sincronizacion.md`, S1). Solo trabaja con
/// contenido: qué es cada cosa y cómo se junta lo decide la app.
public actor ObjectSync {
    /// En la meta del head: qué es el objeto y su id de Havebee.
    public static let kindKey = "kind"
    public static let refKey = "ref"
    /// Marca de borrado: el objeto queda sin partes, con su head, así el reloj sigue subiendo.
    public static let deletedKey = "deleted"
    /// Con más partes que esto, agregar vuelve a subir todo en partes de 4 MB.
    public static let maxParts = 64

    let api: AccountAPI
    let key: AccountKey
    let file: URL?
    public private(set) var ledger: SyncLedger

    /// - Parameter file: dónde se guarda lo que recuerda esta computadora (nil: solo en memoria). Si es
    ///   de otra cuenta, se empieza de cero.
    public init(api: AccountAPI, key: AccountKey, accountId: UUID, file: URL?) {
        self.api = api
        self.key = key
        self.file = file
        let stored = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(SyncLedger.self, from: $0) }
        ledger = stored?.accountId == accountId ? stored! : SyncLedger(accountId: accountId)
    }

    public func id(_ kind: SyncKind, _ ref: String) -> UUID {
        ObjectID.derive(kind, ref, key: key)
    }

    public func entry(_ kind: SyncKind, _ ref: String) -> SyncLedger.Entry? {
        ledger.entries[Self.name(id(kind, ref))]
    }

    /// Cuántas cosas de la cuenta no se usan porque llegaron cambiadas, viejas o de otro lado.
    public var rejectedCount: Int { ledger.rejected?.count ?? 0 }

    private func note(_ id: UUID, rejected: Bool) {
        var all = ledger.rejected ?? []
        if rejected { all.insert(Self.name(id)) } else { all.remove(Self.name(id)) }
        ledger.rejected = all.isEmpty ? nil : all
    }

    // MARK: - Escribir

    /// Reemplaza el contenido entero. Falla con `AccountAPIError.conflict` si otra computadora escribió
    /// algo que esta todavía no leyó: hay que leer los cambios, juntar y volver a intentar.
    @discardableResult
    public func replace(_ kind: SyncKind, _ ref: String, content: Data, meta: [String: String] = [:], bulk: Bool = false) async throws -> ObjectHead {
        // Ninguna otra computadora lo bajaría: mejor avisar acá que ocupar el lugar.
        guard content.count <= kind.maxBytes else { throw SyncError.tooBig }
        let id = id(kind, ref)
        let current = ledger.entries[Self.name(id)]
        let write = try ObjectVault.replace(content, object: id, after: current?.seen, meta: fullMeta(meta, kind, ref), key: key)
        let version = try await upload(write, id: id, append: false, bulk: bulk, expected: current?.version ?? 0)
        record(id, kind, ref, version: version, head: write.state)
        return write.state
    }

    /// Agrega al final. Si el objeto no existe, está borrado o ya tiene demasiadas partes, sube `whole()`
    /// (el contenido entero, con lo agregado) como generación nueva.
    @discardableResult
    public func append(_ kind: SyncKind, _ ref: String, data: Data, meta: [String: String]? = nil, bulk: Bool = false,
                       whole: @Sendable () throws -> Data) async throws -> ObjectHead {
        let id = id(kind, ref)
        guard let current = ledger.entries[Self.name(id)], let seen = current.seen, current.have == seen,
              seen.meta[Self.deletedKey] != "1", !current.destroyed,
              seen.parts + (data.count + ObjectVault.partSize - 1) / ObjectVault.partSize <= Self.maxParts,
              seen.size + data.count <= kind.maxBytes else {
            let previous = ledger.entries[Self.name(id)]?.seen?.meta
            return try await replace(kind, ref, content: try whole(), meta: Self.appMeta(meta ?? previous ?? [:]), bulk: bulk)
        }
        guard !data.isEmpty else { return seen }
        let write = try ObjectVault.append(data, to: seen, meta: meta.map { fullMeta($0, kind, ref) }, key: key)
        let version = try await upload(write, id: id, append: true, bulk: bulk, expected: current.version)
        record(id, kind, ref, version: version, head: write.state)
        return write.state
    }

    /// Deja una marca de borrado: sin partes (el servidor libera el espacio) y con el head, así ninguna
    /// computadora acepta después una versión vieja.
    public func delete(_ kind: SyncKind, _ ref: String) async throws {
        guard let current = entry(kind, ref), current.seen != nil, !current.destroyed else { return }
        try await replace(kind, ref, content: Data(), meta: [Self.deletedKey: "1"])
    }

    /// Lo borra del servidor del todo. Solo para objetos que no se vuelven a crear (los paquetes de traspaso).
    public func destroy(_ kind: SyncKind, _ ref: String) async throws {
        let id = id(kind, ref)
        guard var current = ledger.entries[Self.name(id)], !current.destroyed, current.version > 0 else { return }
        current.version = try await api.deleteObject(id, version: current.version).version
        current.destroyed = true
        ledger.entries[Self.name(id)] = current
        save()
    }

    // MARK: - Leer

    /// Lee la lista de cambios desde la última vez y comprueba cada head. Devuelve lo que cambió en otras
    /// computadoras (lo que escribió esta no vuelve) y los heads que no pasaron la verificación.
    public func pull() async throws -> (changes: [SyncChange], problems: [SyncProblem]) {
        var changes: [SyncChange] = []
        var problems: [SyncProblem] = []
        while true {
            let page = try await api.changes(since: ledger.cursor)
            for change in page.objects {
                let name = Self.name(change.id)
                var current = ledger.entries[name]
                if change.deleted {
                    guard var known = current, !known.destroyed else { continue }
                    known.destroyed = true
                    known.version = change.version
                    ledger.entries[name] = known
                    changes.append(SyncChange(kind: known.kind, ref: known.ref, id: change.id, head: nil))
                    continue
                }
                guard let blob = change.head else { continue }
                do {
                    let head = try ObjectVault.openHead(blob, object: change.id, last: current?.seen, key: key)
                    guard let kind = head.meta[Self.kindKey].flatMap(SyncKind.init(rawValue:)), let ref = head.meta[Self.refKey],
                          id(kind, ref) == change.id else { throw VaultError.tampered }
                    if head == current?.seen && current?.destroyed == false {
                        // Lo escribió esta computadora, o ya se vio.
                        current?.version = change.version
                        ledger.entries[name] = current
                        continue
                    }
                    ledger.entries[name] = SyncLedger.Entry(kind: kind, ref: ref, version: change.version, seen: head,
                                                            have: current?.have, destroyed: false)
                    changes.append(SyncChange(kind: kind, ref: ref, id: change.id, head: head))
                    note(change.id, rejected: false)
                } catch let error as VaultError {
                    // Uno de una versión más nueva de Havebee no es trampa.
                    if error != .unsupportedVersion { note(change.id, rejected: true) }
                    problems.append(SyncProblem(id: change.id, error: error))
                }
            }
            ledger.cursor = max(ledger.cursor, page.cursor)
            save()
            if !page.more || page.objects.isEmpty { break }
        }
        // Si cambió dos veces en la misma lectura, queda solo lo último.
        var latest: [UUID: Int] = [:]
        for (index, change) in changes.enumerated() { latest[change.id] = index }
        return (changes.enumerated().filter { latest[$0.element.id] == $0.offset }.map(\.element), problems)
    }

    /// Lo que se bajó de un objeto.
    public enum Content: Equatable, Sendable {
        /// El contenido entero (era nuevo para esta computadora, o se reemplazó).
        case whole(Data)
        /// Solo lo que se agregó al final desde la última vez.
        case appended(Data)
        /// No cambió desde la última vez.
        case unchanged
    }

    /// Baja el contenido hasta el último head comprobado. `apply` lo guarda; recién si no falla, esta
    /// computadora lo da por tenido.
    public func fetch(_ kind: SyncKind, _ ref: String, apply: @Sendable (Content) throws -> Void) async throws {
        let id = id(kind, ref)
        guard var current = ledger.entries[Self.name(id)], let seen = current.seen, !current.destroyed else { throw SyncError.unknown(id) }
        if current.have == seen {
            try apply(.unchanged)
            return
        }
        // Los tamaños, antes de pedir nada. Muchas partes casi vacías también cuestan: `append` no pasa de `maxParts`.
        let fullParts = (seen.size + ObjectVault.partSize - 1) / ObjectVault.partSize
        guard seen.size <= kind.maxBytes, seen.parts <= max(Self.maxParts, fullParts) else {
            note(id, rejected: true)
            save()
            throw SyncError.tampered(id)
        }
        let known = current.have.flatMap { $0.generation == seen.generation && $0.parts <= seen.parts ? $0 : nil }
        let data: Data
        do {
            var blobs: [Data] = []
            for index in (known?.parts ?? 0)..<seen.parts {
                blobs.append(try await api.part(id, index: index))
            }
            data = try ObjectVault.openParts(blobs, head: seen, after: known, key: key)
        } catch let error as AccountAPIError where error.code != "not_found" {
            throw error
        } catch {
            // Si otra computadora lo cambió mientras tanto, no es trampa: hay que volver a leer. Si el
            // servidor sigue en la misma versión, lo que mandó no es lo que dice el head.
            let now = try? await api.object(id).version
            guard now == current.version else { throw SyncError.stale(id) }
            note(id, rejected: true)
            save()
            throw SyncError.tampered(id)
        }
        try apply(known == nil ? .whole(data) : .appended(data))
        note(id, rejected: false)
        current.have = seen
        ledger.entries[Self.name(id)] = current
        save()
    }

    /// La próxima vez que se baje, que venga entero (lo de esta computadora ya no es lo que se bajó).
    public func forgetContent(_ kind: SyncKind, _ ref: String) {
        let name = Self.name(id(kind, ref))
        guard var current = ledger.entries[name], current.have != nil else { return }
        current.have = nil
        ledger.entries[name] = current
        save()
    }

    /// Olvida del todo los objetos que cumplen `matches` (su head, su meta) y pide la lista entera la próxima
    /// vez: vuelven a aparecer, y lo que esta computadora ya tenía no se baja de nuevo.
    public func forget(where matches: @Sendable (SyncLedger.Entry) -> Bool) {
        let before = ledger.entries.count
        ledger.entries = ledger.entries.filter { !matches($0.value) }
        guard ledger.entries.count != before else { return }
        ledger.cursor = 0
        save()
    }

    /// Los objetos que esta computadora conoce de un tipo, vivos (sin marca de borrado).
    public func known(_ kind: SyncKind) -> [SyncLedger.Entry] {
        ledger.entries.values.filter { $0.kind == kind && !$0.destroyed && $0.seen?.meta[Self.deletedKey] != "1" }
            .sorted { $0.ref < $1.ref }
    }

    // MARK: - Por dentro

    private func upload(_ write: SealedWrite, id: UUID, append: Bool, bulk: Bool, expected: Int) async throws -> Int {
        var upload: UUID?
        if !write.parts.isEmpty {
            let created = try await api.createUpload(bulk: bulk)
            upload = created
            do {
                for (index, part) in write.parts.enumerated() {
                    try await api.putPart(upload: created, index: index, data: part)
                }
            } catch {
                try? await api.discardUpload(created)
                throw error
            }
        }
        do {
            return try await api.commit(id, append: append, expectedVersion: expected, head: write.head, upload: upload).version
        } catch {
            if let upload { try? await api.discardUpload(upload) }
            throw error
        }
    }

    private func record(_ id: UUID, _ kind: SyncKind, _ ref: String, version: Int, head: ObjectHead) {
        ledger.entries[Self.name(id)] = SyncLedger.Entry(kind: kind, ref: ref, version: version, seen: head, have: head, destroyed: false)
        note(id, rejected: false)
        save()
    }

    private func fullMeta(_ meta: [String: String], _ kind: SyncKind, _ ref: String) -> [String: String] {
        var full = meta
        full[Self.kindKey] = kind.rawValue
        full[Self.refKey] = ref
        return full
    }

    /// La meta sin lo que pone el motor (qué es y la marca de borrado).
    static func appMeta(_ meta: [String: String]) -> [String: String] {
        meta.filter { ![kindKey, refKey, deletedKey].contains($0.key) }
    }

    private func save() {
        guard let file else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(ledger).write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            // Si no se puede guardar, la próxima vez se vuelve a leer todo: no se pierde nada.
        }
    }

    static func name(_ id: UUID) -> String { id.uuidString.lowercased() }
}
