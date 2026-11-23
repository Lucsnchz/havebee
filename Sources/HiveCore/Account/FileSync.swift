import CryptoKit
import Foundation

/// Un archivo de esta computadora que se guarda en la cuenta: un archivo del historial de una sesión
/// o de la conversación de su agente (`docs/specs/sincronizacion.md`, 4.4).
public struct SyncedFile: Sendable, Equatable {
    public let kind: SyncKind
    public let ref: String
    public let url: URL
    public let meta: [String: String]
    /// Las conversaciones van como subidas `bulk`: si el servidor se llena, se frenan solo ellas.
    public let bulk: Bool

    public init(kind: SyncKind, ref: String, url: URL, meta: [String: String] = [:], bulk: Bool = false) {
        self.kind = kind
        self.ref = ref
        self.url = url
        self.meta = meta
        self.bulk = bulk
    }
}

/// Qué parte de cada archivo ya está en la cuenta (o se bajó de ella): el tamaño, la fecha y el hash.
public struct FileSyncLedger: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var size: Int
        public var modified: Double
        public var hash: Data
    }

    public var accountId: UUID
    public var entries: [String: Entry] = [:]

    public init(accountId: UUID) {
        self.accountId = accountId
    }
}

/// Sube archivos que crecen por el final: solo lo nuevo, o entero si cambió por dentro (una reparación
/// del historial, el `/clear` de Codex). Lo detecta comparando el hash de lo que ya se subió.
public actor FileSync {
    public let objects: ObjectSync
    private let file: URL?
    /// Si un archivo de acá cambió y lo que baja lo va a reemplazar, antes se copia acá.
    private let backups: URL?
    private var ledger: FileSyncLedger

    public init(objects: ObjectSync, accountId: UUID, file: URL?, backups: URL? = nil) {
        self.objects = objects
        self.file = file
        self.backups = backups
        if let file, let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(FileSyncLedger.self, from: data),
           stored.accountId == accountId {
            ledger = stored
        } else {
            ledger = FileSyncLedger(accountId: accountId)
        }
    }

    public func entry(_ kind: SyncKind, _ ref: String) -> FileSyncLedger.Entry? { ledger.entries[Self.key(kind, ref)] }

    /// Sube lo que cambió desde la última vez. Un archivo con el mismo tamaño y la misma fecha ni se lee.
    /// Devuelve los bytes que subió.
    @discardableResult
    public func upload(_ synced: SyncedFile) async throws -> Int {
        let key = Self.key(synced.kind, synced.ref)
        guard let (size, modified) = Self.stat(synced.url) else { return 0 }
        let live = await isLive(synced)
        let previous = ledger.entries[key]
        if let previous, previous.size == size, previous.modified == modified, live { return 0 }
        let data = try Data(contentsOf: synced.url, options: .mappedIfSafe)
        var hasher = SHA256()
        var keepsStart = false
        if let previous, previous.size <= data.count {
            hasher.update(data: data.prefix(previous.size))
            keepsStart = Data(hasher.finalize()) == previous.hash
            hasher.update(data: data.dropFirst(previous.size))
        } else {
            hasher.update(data: data)
        }
        let hash = Data(hasher.finalize())
        var sent = 0
        if keepsStart, live, let previous {
            if data.count > previous.size {
                let tail = Data(data.dropFirst(previous.size))
                try await objects.append(synced.kind, synced.ref, data: tail, meta: synced.meta, bulk: synced.bulk, whole: { data })
                sent = tail.count
            }
        } else {
            try await objects.replace(synced.kind, synced.ref, content: data, meta: synced.meta, bulk: synced.bulk)
            sent = data.count
        }
        ledger.entries[key] = FileSyncLedger.Entry(size: data.count, modified: modified, hash: hash)
        save()
        return sent
    }

    /// Si cambió desde la última subida (sin leerlo: el tamaño y la fecha), o ya no está en la cuenta.
    public func needsUpload(_ synced: SyncedFile) async -> Bool {
        guard let (size, modified) = Self.stat(synced.url) else { return false }
        guard let previous = ledger.entries[Self.key(synced.kind, synced.ref)], previous.size == size,
              previous.modified == modified else { return true }
        return !(await isLive(synced))
    }

    /// Sigue en la cuenta (no lo borró la regla de los 14 días ni otra computadora).
    private func isLive(_ synced: SyncedFile) async -> Bool {
        let remote = await objects.entry(synced.kind, synced.ref)
        return remote.map { !$0.destroyed && $0.seen != nil && $0.seen?.meta[ObjectSync.deletedKey] != "1" } ?? false
    }

    /// Lo saca de la cuenta (queda la marca de borrado). El archivo de esta computadora no se toca.
    /// Olvida lo que se anotó de los archivos que cumplen `matches` (por `kind/ref`), sin tocar la cuenta.
    public func forget(where matches: @Sendable (String) -> Bool) {
        let before = ledger.entries.count
        ledger.entries = ledger.entries.filter { !matches($0.key) }
        if ledger.entries.count != before { save() }
    }

    public func delete(_ kind: SyncKind, _ ref: String) async throws {
        try await objects.delete(kind, ref)
        ledger.entries[Self.key(kind, ref)] = nil
        save()
    }

    /// Baja a `url` el archivo que escribió otra computadora: lo nuevo, o entero si el de acá no es el
    /// que se bajó la última vez. Devuelve si cambió algo.
    @discardableResult
    public func download(_ kind: SyncKind, _ ref: String, to url: URL) async throws -> Bool {
        let key = Self.key(kind, ref)
        let local = Self.stat(url)
        if local?.size != ledger.entries[key]?.size {
            await objects.forgetContent(kind, ref)
            // Lo de acá no es lo que se bajó (por ejemplo, se escribió sin conexión): queda una copia.
            if local != nil, let backups {
                let stamp = Int(Date().timeIntervalSince1970)
                try? FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
                try? FileManager.default.copyItem(at: url, to: backups.appendingPathComponent("\(stamp)-\(url.lastPathComponent)"))
            }
        }
        let wrote = WriteFlag()
        try await objects.fetch(kind, ref) { content in
            switch content {
            case .whole(let data):
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                wrote.value = true
            case .appended(let data):
                guard !data.isEmpty else { return }
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                wrote.value = true
            case .unchanged:
                break
            }
        }
        guard wrote.value, let (size, modified) = Self.stat(url) else { return false }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        ledger.entries[key] = FileSyncLedger.Entry(size: size, modified: modified, hash: Data(SHA256.hash(data: data)))
        save()
        return true
    }

    // MARK: - Por dentro

    static func key(_ kind: SyncKind, _ ref: String) -> String { "\(kind.rawValue)/\(ref)" }

    static func stat(_ url: URL) -> (size: Int, modified: Double)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attributes[.modificationDate] as? Date else { return nil }
        return ((attributes[.size] as? NSNumber)?.intValue ?? 0, date.timeIntervalSince1970)
    }

    private func save() {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(ledger) else { return }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

/// Para saber desde afuera si el closure de `fetch` escribió.
private final class WriteFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
