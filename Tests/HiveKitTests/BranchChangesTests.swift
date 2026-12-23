import Foundation
import Testing
@testable import HiveCore
@testable import HiveKit

@Suite("Todo lo que cambió una rama desde su commit de partida")
struct BranchChangesTests {
    @Test("Cuenta lo que está en commits, lo que no y los archivos nuevos; el diff de cada uno sale desde ahí")
    func all() throws {
        let repo = GitRepo()
        repo.write("uno.txt", "a\nb\nc\n")
        repo.write("viejo.txt", (1...20).map { "línea \($0)" }.joined(separator: "\n") + "\n")
        repo.commit("Base")
        let base = try #require(repo.git.revision("HEAD", in: repo.path))
        repo.write("uno.txt", "a\nB\nc\nd\n")
        repo.sh("git mv viejo.txt nuevo.txt")
        repo.commit("En un commit")
        repo.write("uno.txt", "a\nB\nc\nd\ne\n")
        repo.write("carpeta/sin seguimiento ñ.txt", "x\ny")
        repo.sh("rm README.md")

        let changes = try #require(repo.git.changes(since: base, in: repo.path))
        #expect(changes.changes.map(\.path) == ["README.md", "carpeta/sin seguimiento ñ.txt", "nuevo.txt", "uno.txt"])
        #expect(changes.changes.map { $0.badge(staged: false) } == ["D", "U", "R", "M"])
        #expect(changes.changes[2].originalPath == "viejo.txt")
        #expect(changes.count == .init(files: 4, added: 5, removed: 2))
        let one = repo.git.diff(for: changes.changes[3], since: base, in: repo.path)
        #expect(one.addedCount == 3 && one.removedCount == 1)
        #expect(repo.git.diff(for: changes.changes[1], since: base, in: repo.path).addedCount == 2)
        #expect(repo.git.diff(for: changes.changes[2], since: base, in: repo.path).message?.contains("viejo.txt") == true)
        // Mirar no toca el índice ni los archivos.
        #expect(repo.sh("git status --porcelain").stdout.split(separator: "\n").count == 3)
        #expect(repo.git.changes(since: "no-existe", in: repo.path) == nil)
    }
}
