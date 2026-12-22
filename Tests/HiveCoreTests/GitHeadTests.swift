import Foundation
import Testing
@testable import HiveCore

/// El git de verdad, que se puede romper: con el archivo `roto` presente, falla con ese texto.
struct BreakableGit {
    let dir = TempDir("hive-git-roto")
    let git: GitCLI
    static let license = "You have not agreed to the Xcode license agreements. Please run 'sudo xcodebuild -license' from within a "
        + "Terminal window to review and agree to the Xcode and Apple SDKs license."

    init() {
        let script = dir.write("git", """
        #!/bin/sh
        if [ -f '\(dir.path)/roto' ]; then cat '\(dir.path)/roto' >&2; exit 69; fi
        exec /usr/bin/git "$@"
        """)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        git = GitCLI(executable: script.path)
    }

    func fail(_ message: String = license) { dir.write("roto", message) }
    func repair() { try? FileManager.default.removeItem(atPath: dir.path + "/roto") }
}

@Suite("Qué contesta git sobre la rama")
struct GitHeadTests {
    @Test("Rama, sin rama y error son tres respuestas distintas")
    func threeAnswers() {
        let repo = GitRepo(), breakable = BreakableGit()
        #expect(breakable.git.head(repo.path) == .branch("main"))
        repo.sh("git checkout -q --detach")
        #expect(breakable.git.head(repo.path) == .none)
        breakable.fail()
        #expect(breakable.git.head(repo.path) == .failed(GitProblem(message: BreakableGit.license)))
        #expect(breakable.git.currentBranch(repo.path) == nil)
    }

    @Test("Una carpeta que no es un repo, o que no existe, no es un error de git")
    func notARepository() {
        let git = GitCLI(), plain = TempDir()
        #expect(git.head(plain.path) == .none)
        #expect(git.head(plain.path + "/no-existe") == .none)
        // Aunque git esté roto: si la carpeta no existe, no hace falta preguntarle.
        let breakable = BreakableGit()
        breakable.fail()
        #expect(breakable.git.head(plain.path + "/no-existe") == .none)
    }

    @Test("Un git que no arranca, que tarda demasiado o una configuración rota sí son errores")
    func failures() {
        let repo = GitRepo()
        #expect(GitCLI(executable: "/no/existe/git").head(repo.path).problem != nil)
        repo.sh("echo '[core' > .git/config")
        #expect(GitCLI().head(repo.path).problem?.message.contains("bad config") == true)
        #expect(GitProblem(CommandResult(status: CommandResult.timedOutStatus, stderr: "git tardó demasiado"))?.message == "git tardó demasiado")
        #expect(GitProblem(CommandResult(status: 128))?.message == "git terminó con el código 128.")
        // HEAD suelto con una advertencia de por medio: contestó.
        #expect(GitProblem(CommandResult(status: 1, stderr: "warning: unable to access '/x/.gitconfig'\n")) == nil)
        #expect(GitProblem(CommandResult(status: 1, stderr: "xcrun: error: invalid active developer path"))?.fix == nil)
    }

    @Test("Con la licencia de Xcode sin aceptar, dice el comando")
    func license() {
        #expect(GitProblem(message: BreakableGit.license).fix == "sudo xcodebuild -license accept")
        #expect(GitProblem(message: "fatal: detected dubious ownership").fix == nil)
    }

    @Test("Al elegir una carpeta, un git roto no se confunde con «no es un repo»")
    func inspect() throws {
        let repo = GitRepo(), breakable = BreakableGit()
        #expect(try MainRepoResolver.inspect(repo.path, git: breakable.git)?.head == "main")
        breakable.fail()
        #expect(throws: GitProblem(message: BreakableGit.license)) { try MainRepoResolver.inspect(repo.path, git: breakable.git) }
        breakable.repair()
        #expect(try MainRepoResolver.inspect(TempDir().path, git: breakable.git) == nil)
    }
}
