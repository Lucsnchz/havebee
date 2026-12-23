import Foundation

/// Cómo estaban los archivos de una carpeta cuando empezó un pedido, para saber después cuáles cambió. No escribe
/// nada en el repo.
public struct FolderMark: Equatable, Sendable {
    /// Tamaño y fecha de un archivo que ya tenía cambios. Los dos en nil: no estaba.
    struct Stamp: Equatable, Sendable {
        let size: Int?
        let modified: Date?

        init(_ path: String, in dir: String) {
            let values = try? URL(fileURLWithPath: dir).appendingPathComponent(path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            size = values?.fileSize
            modified = values?.contentModificationDate
        }
    }

    public let commit: String
    let files: [String: Stamp]
}

extension GitClient {
    public func mark(in dir: String) -> FolderMark? {
        guard let commit = revision("HEAD", in: dir), let changes = changes(since: commit, in: dir) else { return nil }
        return FolderMark(commit: commit, files: Dictionary(changes.changes.map { ($0.path, .init($0.path, in: dir)) }, uniquingKeysWith: { first, _ in first }))
    }

    /// Los archivos que cambiaron desde la marca, estén en commits o no. Uno que ya tenía cambios y nadie tocó, no va.
    public func changes(since mark: FolderMark, in dir: String) -> [GitChange]? {
        changes(since: mark.commit, in: dir)?.changes.filter { mark.files[$0.path] != .init($0.path, in: dir) }
    }
}
