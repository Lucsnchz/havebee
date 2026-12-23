import Foundation
@testable import HiveCore
import Testing

@Suite("Qué cambió un pedido")
struct FolderMarkTests {
    @Test("Solo lo que cambió después de la marca, esté en un commit o no")
    func sinceMark() throws {
        let repo = GitRepo(name: "marca")
        for name in ["a", "b", "c", "d"] { repo.write(name, "uno\n") }
        repo.sh("git add -A && git commit -qm base")
        // Lo que ya habías tocado vos.
        repo.write("a", "mío\n")
        repo.write("b", "mío\n")
        repo.write("nuevo-de-antes", "x\n")
        try FileManager.default.removeItem(atPath: repo.path + "/d")
        let mark = try #require(repo.git.mark(in: repo.path))
        #expect(repo.git.changes(since: mark, in: repo.path) == [])
        repo.write("b", "mío y de la IA\n")
        repo.write("nuevo", "x\n")
        repo.write("c", "dos\n")
        repo.sh("git commit -qm 'de la IA' -- c")
        #expect(repo.git.changes(since: mark, in: repo.path)?.map(\.path) == ["b", "c", "nuevo"])
        #expect(repo.git.mark(in: "/no-existe") == nil)
    }
}
