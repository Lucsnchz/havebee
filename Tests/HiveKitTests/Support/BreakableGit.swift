import Foundation
import HiveCore

/// El git de verdad, que se puede romper como lo rompe macOS: mientras está roto, cualquier llamada falla
/// con ese texto.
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
