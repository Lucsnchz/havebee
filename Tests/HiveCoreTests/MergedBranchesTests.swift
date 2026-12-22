import Foundation
import Testing
@testable import HiveCore

/// Un repo publicado con una rama de trabajo, y otra copia que hace de GitLab: mergea y publica por su cuenta.
private final class MergeRepo {
    let repo = GitRepo()
    let remote: String
    /// La copia desde donde se mergea «en GitLab».
    let lab: String

    init() {
        remote = repo.addRemote()
        lab = repo.dir.subdir("lab").path
        repo.sh("git clone -q \(shellQuote(remote)) \(shellQuote(lab))")
        sh("git config user.email lab@example.com && git config user.name Lab && git config commit.gpgsign false", in: lab)
    }

    @discardableResult
    func sh(_ command: String, in dir: String? = nil) -> CommandResult {
        let r = repo.sh(command, in: dir)
        #expect(r.ok, "\(command): \(r.errorMessage)")
        return r
    }

    /// Una rama nueva desde `base` con un commit por archivo, publicada.
    func branch(_ name: String, from base: String = "main", files: [String] = ["a.txt"], push: Bool = true) {
        sh("git switch -q -c \(name) \(base)")
        for file in files {
            repo.write("\(name)-\(file)", "\(name)\n")
            repo.commit("\(name): \(file)")
        }
        if push { sh("git push -q -u origin \(name) 2>&1") }
        sh("git switch -q main")
    }

    /// Mergea en el remoto, como el botón de GitLab, y opcionalmente borra la rama de ahí.
    func mergeRemotely(_ name: String, _ how: String = "--no-ff", deletes: Bool = false) {
        sh("git fetch -q && git switch -q main && git pull -q --ff-only && git merge -q \(how) origin/\(name)", in: lab)
        if how == "--squash" { sh("git commit -q -m 'MR \(name)'", in: lab) }
        sh("git push -q origin main 2>&1" + (deletes ? " && git push -q origin --delete \(name) 2>&1" : ""), in: lab)
    }

    func read(_ branches: [String], gone: Set<String> = [], previous: MergedBranches? = nil, git: GitClient? = nil) -> MergedBranches? {
        let known = RepositoryBranches(local: repo.git.localBranches(repo.path), remote: repo.git.remoteBranches(repo.path), worktrees: [])
        return MergedBranches.inspect(repo: repo.path, branches: branches, known: known, gone: gone, previous: previous, git: git ?? repo.git)
    }
}

/// Cuenta las llamadas a git.
private final class CountingRunner: CommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [[String]] = []
    var calls: [[String]] { lock.withLock { log } }

    func run(_ executable: String, _ args: [String], cwd: String?, environment: [String: String]) -> CommandResult {
        run(executable, args, cwd: cwd, environment: environment, timeout: 60)
    }

    func run(_ executable: String, _ args: [String], cwd: String?, environment: [String: String], timeout: TimeInterval) -> CommandResult {
        lock.withLock { log.append(args) }
        return ProcessCommandRunner().run(executable, args, cwd: cwd, environment: environment, timeout: timeout)
    }
}

@Suite("Ramas que ya están en main")
struct MergedBranchesTests {
    @Test("Un MR mergeado se nota recién al traer los cambios, aunque tu main siga atrás")
    func mergedInTheRemote() throws {
        let r = MergeRepo()
        r.branch("pagos")
        r.branch("envios")
        #expect(try #require(r.read(["main", "pagos", "envios"])).marks.isEmpty)
        r.mergeRemotely("pagos")
        #expect(try #require(r.read(["main", "pagos", "envios"])).marks.isEmpty)
        r.sh("git fetch -q")
        let read = try #require(r.read(["main", "pagos", "envios"]))
        #expect(read.main == "main")
        #expect(read.marks == ["pagos": .merged])
        // Y al ponerte al día sigue siendo cierto.
        r.sh("git pull -q --ff-only")
        #expect(try #require(r.read(["main", "pagos"])).marks == ["pagos": .merged])
    }

    @Test("Sin commits propios no se marca: ni recién creada, ni al día con main, ni salida de otra rama ya mergeada")
    func branchesWithoutWork() throws {
        let r = MergeRepo()
        r.sh("git branch nueva && git branch vieja")
        r.branch("pagos")
        r.sh("git branch desde-pagos pagos")
        r.mergeRemotely("pagos")
        r.sh("git fetch -q && git pull -q --ff-only")
        r.sh("git switch -q vieja && git merge -q main && git switch -q main")
        #expect(try #require(r.read(["nueva", "vieja", "desde-pagos", "pagos"])).marks == ["pagos": .merged])
    }

    @Test("Un commit que tiraste con reset no cuenta como trabajo de la rama")
    func droppedCommit() throws {
        let r = MergeRepo()
        r.branch("prueba", push: false)
        r.sh("git switch -q prueba && git reset -q --hard main && git switch -q main")
        #expect(try #require(r.read(["prueba"])).marks.isEmpty)
        // Un reset que no tira nada no borra lo que ya hizo.
        r.branch("pagos")
        r.sh("git switch -q pagos && git reset -q --hard HEAD && git switch -q main && git merge -q --ff-only pagos && git push -q 2>&1")
        #expect(try #require(r.read(["prueba", "pagos"])).marks == ["pagos": .merged])
    }

    @Test("Mergeada sin commit de merge, y con rebase antes")
    func fastForwardAndRebase() throws {
        let r = MergeRepo()
        r.branch("uno")
        r.branch("dos")
        r.mergeRemotely("uno", "--ff-only")
        r.sh("git fetch -q && git pull -q --ff-only")
        r.sh("git switch -q dos && git rebase -q main && git push -q -f 2>&1 && git switch -q main")
        #expect(try #require(r.read(["uno", "dos"])).marks == ["uno": .merged])
        r.mergeRemotely("dos", "--ff-only")
        r.sh("git fetch -q")
        #expect(try #require(r.read(["uno", "dos"])).marks == ["uno": .merged, "dos": .merged])
        // Un rebase que no tenía nada que llevar.
        r.sh("git branch vacia HEAD~1 && git switch -q vacia && git rebase -q origin/main && git switch -q main")
        #expect(try #require(r.read(["vacia"])).marks.isEmpty)
    }

    @Test("La copia de una rama que hizo otro se marca si entró con un merge")
    func someoneElsesBranch() throws {
        let r = MergeRepo()
        r.sh("git switch -q -c ajena && git commit -q --allow-empty -m ajeno && git push -q origin ajena 2>&1", in: r.lab)
        r.sh("git fetch -q && git switch -q ajena && git switch -q main")
        #expect(try #require(r.read(["ajena"])).marks.isEmpty)
        r.mergeRemotely("ajena")
        r.sh("git fetch -q")
        #expect(try #require(r.read(["ajena"])).marks == ["ajena": .merged])
    }

    @Test("Una rama local salida de otra que termina igual no es la copia de una del remoto")
    func sameEnding() throws {
        let r = MergeRepo()
        r.branch("feature/checkout")
        r.sh("git branch checkout feature/checkout")
        r.mergeRemotely("feature/checkout")
        r.sh("git fetch -q")
        #expect(try #require(r.read(["checkout", "feature/checkout"])).marks == ["feature/checkout": .merged])
    }

    @Test("La copia de una rama sin commits propios no se marca porque main se haya juntado consigo misma en un pull",
          arguments: ["git pull -q --no-rebase", "git fetch -q && git merge -q origin/main"])
    func mainMergedWithItself(update: String) throws {
        let r = MergeRepo()
        r.sh("""
        git commit -q --allow-empty -m suyo && git push -q 2>&1 && git push -q origin main:vacia 2>&1 \
        && git switch -q -c hecha && git commit -q --allow-empty -m hecha && git push -q origin hecha 2>&1 \
        && git switch -q main && git merge -q --no-ff hecha && git push -q 2>&1
        """, in: r.lab)
        // Vos tenías un commit sin publicar: tu pull deja lo de ellos como segundo padre del merge. Y otra vez.
        for file in ["a", "b"] {
            r.repo.write(file, file)
            r.repo.commit("mío \(file)")
            r.sh(update)
            r.sh("git push -q 2>&1")
            r.sh("git pull -q --ff-only && git commit -q --allow-empty -m 'otro \(file)' && git push -q 2>&1", in: r.lab)
        }
        r.repo.write("c", "c")
        r.repo.commit("mío c")
        r.sh(update)
        r.sh("git push -q 2>&1")
        r.sh("git switch -q vacia && git switch -q hecha && git switch -q main")
        #expect(try #require(r.read(["vacia", "hecha"])).marks == ["hecha": .merged])
    }

    @Test("Mergeada solo en tu main: lo dice, y al publicar pasa a estar en main")
    func mergedLocally() throws {
        let r = MergeRepo()
        r.branch("pagos")
        r.sh("git merge -q --no-ff pagos")
        #expect(try #require(r.read(["pagos"])).marks == ["pagos": .mergedLocally])
        r.sh("git push -q 2>&1")
        #expect(try #require(r.read(["pagos"])).marks == ["pagos": .merged])
    }

    @Test("Con squash y la rama remota borrada dice que no lo pudo comprobar; si la remota sigue, no dice nada")
    func squashed() throws {
        let r = MergeRepo()
        r.branch("pagos", files: ["a.txt", "b.txt"])
        r.branch("envios")
        r.mergeRemotely("pagos", "--squash", deletes: true)
        r.sh("git fetch -q --prune")
        let gone = Set(["pagos", "envios"].filter { name in
            r.sh("git switch -q \(name)")
            defer { r.sh("git switch -q main") }
            return r.repo.git.status(r.repo.path)?.upstreamGone == true
        })
        #expect(gone == ["pagos"])
        #expect(try #require(r.read(["pagos", "envios"], gone: gone)).marks == ["pagos": .unverified])
        // Mergeada de verdad y con la remota borrada: no hay duda.
        r.mergeRemotely("envios", deletes: true)
        r.sh("git fetch -q --prune")
        #expect(try #require(r.read(["pagos", "envios"], gone: ["pagos", "envios"])).marks == ["pagos": .unverified, "envios": .merged])
    }

    @Test("Sin remoto compara con tu main; la principal nunca se marca, se llame como se llame")
    func withoutRemote() throws {
        let repo = GitRepo()
        repo.sh("git switch -q -c pagos && git commit -q --allow-empty -m pago && git switch -q main && git merge -q pagos")
        func read(_ branches: [String]) -> MergedBranches? {
            MergedBranches.inspect(repo: repo.path, branches: branches, known: RepositoryBranches(local: repo.git.localBranches(repo.path), remote: [], worktrees: []),
                                   gone: [], previous: nil, git: repo.git)
        }
        let result = try #require(read(["main", "pagos"]))
        #expect(result.marks == ["pagos": .merged])
        #expect(result.lastFetch == nil && !result.isStale(now: Date()))

        let develop = GitRepo(branch: "develop")
        _ = develop.addRemote()
        develop.sh("git switch -q -c pagos && git commit -q --allow-empty -m pago && git switch -q develop && git merge -q pagos && git push -q 2>&1")
        let known = RepositoryBranches(local: develop.git.localBranches(develop.path), remote: develop.git.remoteBranches(develop.path), worktrees: [])
        let other = try #require(MergedBranches.inspect(repo: develop.path, branches: ["develop", "pagos"], known: known, gone: ["develop"],
                                                        previous: nil, git: develop.git))
        #expect(other.main == "develop" && other.marks == ["pagos": .merged])
    }

    @Test("Si no se sabe cuál es la principal o git falla, no afirma nada")
    func unknown() {
        let trunk = GitRepo(branch: "trunk")
        #expect(MergedBranches.inspect(repo: trunk.path, branches: ["x"], known: RepositoryBranches(local: ["trunk", "x"], remote: [], worktrees: []),
                                       gone: ["x"], previous: nil, git: trunk.git) == nil)
        let r = MergeRepo(), breakable = BreakableGit()
        r.branch("pagos")
        breakable.fail()
        #expect(r.read(["pagos"], gone: ["pagos"], git: breakable.git) == nil)
    }

    @Test("La principal: la del remoto primero, y si no existe, main o master")
    func mainBranch() {
        #expect(MainBranch.find(local: ["main", "develop"], remote: ["origin/develop"], defaultRemote: "origin/develop")
            == MainBranch(name: "develop", remoteRef: "refs/remotes/origin/develop", localRef: "refs/heads/develop"))
        #expect(MainBranch.find(local: ["main"], remote: ["origin/x"], defaultRemote: "origin/viejo")?.name == "main")
        #expect(MainBranch.find(local: ["master"], remote: [], defaultRemote: nil) == MainBranch(name: "master", remoteRef: nil, localRef: "refs/heads/master"))
        #expect(MainBranch.find(local: ["x"], remote: ["gitlab/main"], defaultRemote: "gitlab/main")?.remoteRef == "refs/remotes/gitlab/main")
        #expect(MainBranch.find(local: ["trunk"], remote: [], defaultRemote: nil) == nil)
        #expect(MainBranch.isProtected("master", main: "develop") && MainBranch.isProtected("develop", main: "develop"))
        #expect(!MainBranch.isProtected("pagos", main: nil))
    }

    @Test("Cuándo trajiste cambios por última vez, también desde un worktree; un fetch que falló no cuenta")
    func lastFetch() throws {
        let r = MergeRepo()
        let ref = "refs/remotes/origin/main", git = r.repo.git
        let tree = r.repo.dir.url.path + "/arbol"
        r.sh("git worktree add -q -b otra \(shellQuote(tree)) && git fetch -q")
        let common = r.repo.path + "/.git"
        func date(_ file: String, _ seconds: TimeInterval) throws {
            try FileManager.default.setAttributes([.modificationDate: Date.reference.addingTimeInterval(seconds)], ofItemAtPath: common + "/" + file)
        }
        try date("logs/refs/remotes/origin/main", 0)
        try date("FETCH_HEAD", 100)
        #expect(git.lastFetch(r.repo.path, of: ref) == .reference.addingTimeInterval(100))
        r.sh("git fetch -q", in: tree)
        try date("worktrees/arbol/FETCH_HEAD", 200)
        #expect(git.lastFetch(r.repo.path, of: ref) == .reference.addingTimeInterval(200))
        try Data().write(to: URL(fileURLWithPath: common + "/worktrees/arbol/FETCH_HEAD"))
        #expect(git.lastFetch(r.repo.path, of: ref) == .reference.addingTimeInterval(100))
        #expect(git.lastFetch(TempDir().path, of: ref) == nil)

        var merged = MergedBranches(main: "main", lastFetch: .reference)
        #expect(!merged.isStale(now: .reference.addingTimeInterval(86_000)))
        #expect(merged.isStale(now: .reference.addingTimeInterval(87_000)))
        merged.lastFetch = nil
        #expect(!merged.isStale(now: .reference))
    }

    @Test("Con cientos de ramas son unas pocas llamadas a git, y lo ya leído no se vuelve a leer")
    func manyBranches() throws {
        let r = MergeRepo()
        r.branch("pagos")
        r.mergeRemotely("pagos")
        r.sh("git fetch -q")
        // Todas con un commit sin mergear.
        r.sh("tip=$(git commit-tree -p main -m pendiente main^{tree}); for i in $(seq 1 400); do echo \"create refs/heads/tarea/$i $tip\"; done | git update-ref --stdin")
        let names = r.repo.git.localBranches(r.repo.path)
        #expect(names.count > 400)
        let counting = CountingRunner()
        let git = GitCLI(runner: counting)
        let first = try #require(r.read(names, git: git))
        #expect(first.marks == ["pagos": .merged])
        let calls = counting.calls.count
        #expect(calls <= 8, "\(calls) llamadas")
        #expect(try #require(r.read(names, previous: first, git: git)) == first)
        #expect(!counting.calls.dropFirst(calls).contains { $0.contains("reflog") })
    }

    @Test("La hoja de cierre también mira lo que trajiste del remoto, y con squash no dice que no está")
    func removalReview() throws {
        let r = MergeRepo()
        r.branch("pagos", files: ["a.txt", "b.txt"])
        r.branch("envios")
        r.mergeRemotely("envios", deletes: true)
        r.mergeRemotely("pagos", "--squash", deletes: true)
        r.sh("git fetch -q --prune")
        func review(_ name: String) -> WorktreeRemovalReview {
            let path = r.repo.dir.url.path + "/" + name
            r.sh("git worktree add -q \(shellQuote(path)) \(name)")
            return WorktreeRemovalReview.inspect(branch: name, path: path, repo: r.repo.path, git: r.repo.git)
        }
        let merged = review("envios")
        #expect(merged.unmergedCount == 0 && merged.base == "refs/remotes/origin/main")
        #expect(merged.mergeSummary == "Todos los commits están integrados en origin/main.")
        let squashed = review("pagos")
        #expect(squashed.unmergedCount == 2 && squashed.remoteGone)
        #expect(squashed.mergeSummary.hasPrefix("No pude comprobar si está en main: sus 2 commits no figuran"))
        #expect(squashed.needsTypedName(deleteBranch: true))
    }

    @Test("Con squash y la rama todavía en el remoto, la hoja de cierre no asegura que falte integrarla")
    func squashedKeepingRemote() throws {
        let r = MergeRepo()
        r.branch("pagos", files: ["a.txt", "b.txt"])
        r.branch("envios")
        r.branch("stock")
        r.branch("local", push: false)
        r.mergeRemotely("pagos", "--squash")
        r.sh("git fetch -q --prune")
        func summary(_ name: String, extraCommit: Bool = false) -> String {
            let path = r.repo.dir.url.path + "/" + name
            r.sh("git worktree add -q \(shellQuote(path)) \(name)")
            if extraCommit { r.sh("git commit -q --allow-empty -m más", in: path) }
            return WorktreeRemovalReview.inspect(branch: name, path: path, repo: r.repo.path, git: r.repo.git).mergeSummary
        }
        #expect(summary("pagos") == "2 commits no figuran en main. Puede que el MR los haya juntado en uno (squash) o que falte integrarlos: "
            + "fijate antes de borrar la rama.")
        #expect(summary("stock") == "1 commit no figura en main. Puede que el MR lo haya integrado como otro commit (squash) o que falte integrarlo: "
            + "fijate antes de borrar la rama.")
        // Lo que no publicaste no puede estar en ningún MR.
        #expect(summary("envios", extraCommit: true) == "2 commits sin integrar en main. Si borrás la rama podés perder ese trabajo.")
        #expect(summary("local") == "1 commit sin integrar en main. Si borrás la rama podés perder ese trabajo.")
    }

    @Test("Traer cambios con «Pull» también se entera de que la rama remota ya no existe", arguments: [true, false])
    func pullPrunes(ffOnly: Bool) throws {
        let r = MergeRepo()
        r.branch("pagos")
        r.mergeRemotely("pagos", "--squash", deletes: true)
        #expect(r.repo.git.pull(ffOnly: ffOnly, in: r.repo.path).ok)
        r.sh("git switch -q pagos")
        #expect(try #require(r.repo.git.status(r.repo.path)).upstreamGone)
    }
}

@Suite("El trabajo de una rama, según su registro")
struct BranchWorkTests {
    func work(_ notes: [String], branch: String = "pagos", included: Bool = true) -> BranchWork {
        BranchWork.of(branch, moves: notes.enumerated().map { BranchMove(commit: "c\($0.offset)", note: $0.element) }, remotes: ["origin", "mi/copia"],
                      isIncluded: { _ in included })
    }

    @Test("Commits, cherry-picks y reverts son trabajo; adelantarse a otra rama no")
    func notes() {
        let created = "branch: Created from main"
        for note in ["commit: x", "commit (amend): x", "commit (merge): x", "cherry-pick: x", "revert: x", "am: x"] {
            #expect(work([note, created]) == .own, "\(note)")
        }
        #expect(work(["merge main: Fast-forward", "pull: Fast-forward", created]) == .none)
        #expect(work(["merge main: Fast-forward", "commit: x", created]) == .own)
        #expect(work(["Branch: renamed refs/heads/a to refs/heads/pagos", "commit: x", created]) == .own)
        #expect(work(["branch: Reset to main", "commit: x", created]) == .none)
    }

    @Test("Un rebase cuenta si llevó algo")
    func rebase() {
        #expect(work(["rebase (finish): refs/heads/pagos onto c9", "branch: Created from main"]) == .own)
        #expect(work(["rebase (finish): refs/heads/pagos onto c0", "branch: Created from main"]) == .none)
        #expect(work(["pull --rebase origin main (finish): refs/heads/pagos onto c0", "branch: Created from main"]) == .none)
    }

    @Test("Después de un reset solo vale lo que la rama todavía tiene")
    func reset() {
        let notes = ["reset: moving to main", "commit: x", "branch: Created from main"]
        #expect(work(notes, included: false) == .none)
        #expect(work(notes, included: true) == .own)
    }

    @Test("Lo que vino del remoto o ya no está anotado no se sabe")
    func unknown() {
        #expect(work(["branch: Created from origin/pagos"]) == .unknown)
        #expect(work(["branch: Created from refs/remotes/origin/pagos"]) == .unknown)
        #expect(work(["branch: Created from mi/copia/pagos"]) == .unknown)
        // Otra rama de acá con un nombre que termina igual.
        #expect(work(["branch: Created from feature/pagos"]) == .none)
        #expect(work(["branch: Created from refs/heads/origin/pagos"]) == .none)
        #expect(work(["merge main: Fast-forward"]) == .unknown)
        #expect(work([]) == .unknown)
    }
}
