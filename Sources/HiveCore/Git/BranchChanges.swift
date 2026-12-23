import Foundation

/// Todo lo que cambió en una carpeta desde un commit: lo que ya está en commits, lo que no y los archivos nuevos.
public struct BranchChanges: Equatable, Sendable {
    public let base: String
    public let changes: [GitChange]
    public let added: Int
    public let removed: Int

    public struct Count: Codable, Equatable, Sendable {
        public var files: Int, added: Int, removed: Int
        public init(files: Int, added: Int, removed: Int) {
            self.files = files
            self.added = added
            self.removed = removed
        }
    }

    public var count: Count { Count(files: changes.count, added: added, removed: removed) }
}

extension GitCLI {
    /// Hasta qué tamaño se cuentan las líneas de un archivo nuevo.
    static let maxCounted = 2 << 20

    public func changes(since base: String, in dir: String) -> BranchChanges? {
        let names = run(["diff", "--no-color", "--no-ext-diff", "--name-status", "-z", "-M", base, "--"], in: dir)
        let numbers = run(["diff", "--no-color", "--no-ext-diff", "--shortstat", "-M", base, "--"], in: dir)
        let new = run(["ls-files", "--others", "--exclude-standard", "-z"], in: dir)
        guard names.ok, numbers.ok, new.ok else { return nil }
        var changes = GitParsing.nameStatus(names.stdout)
        var (added, removed) = GitParsing.shortStat(numbers.stdout)
        for path in new.stdout.split(separator: "\0").map(String.init) {
            changes.append(GitChange(code: "??", path: path))
            let file = URL(fileURLWithPath: dir).appendingPathComponent(path)
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), size.isRegularFile == true, size.fileSize ?? 0 <= Self.maxCounted,
                  let data = try? Data(contentsOf: file), !data.prefix(8000).contains(0) else { continue }
            added += data.count { $0 == 10 } + (data.last.map { $0 != 10 } == true ? 1 : 0)
        }
        return BranchChanges(base: base, changes: changes.sorted { $0.path < $1.path }, added: added, removed: removed)
    }

    public func diff(for change: GitChange, since base: String, in dir: String) -> FileDiff {
        guard !change.isUntracked else { return diff(for: change, staged: false, in: dir) }
        let r = run(["diff", "--no-color", "--no-ext-diff", "-M", base, "--"] + (change.originalPath.map { [$0] } ?? []) + [change.path], in: dir)
        guard r.ok else { return FileDiff(message: r.errorMessage) }
        var diff = GitParsing.diff(r.stdout)
        if diff.lines.isEmpty, !diff.isBinary, let original = change.originalPath {
            diff.message = String(localized: "Se renombró desde «\(original)» sin cambios en el contenido.")
        }
        return diff
    }
}

extension GitParsing {
    /// `git diff --name-status -z`: «M\0ruta\0R090\0vieja\0nueva\0».
    static func nameStatus(_ output: String) -> [GitChange] {
        var fields = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        var changes: [GitChange] = []
        while let status = fields.popFirst(), let letter = status.first, let path = fields.popFirst() {
            if letter == "R" || letter == "C" {
                guard let new = fields.popFirst() else { break }
                changes.append(GitChange(code: " \(letter)", path: new, originalPath: path))
            } else {
                changes.append(GitChange(code: " \(letter)", path: path))
            }
        }
        return changes
    }

    /// « 3 files changed, 12 insertions(+), 4 deletions(-)»: git lo dice siempre en inglés con el entorno que usamos.
    static func shortStat(_ output: String) -> (added: Int, removed: Int) {
        func number(before word: String) -> Int {
            output.split(separator: ",").first { $0.contains(word) }.flatMap { Int($0.split(separator: " ").first ?? "") } ?? 0
        }
        return (number(before: "insertion"), number(before: "deletion"))
    }
}
