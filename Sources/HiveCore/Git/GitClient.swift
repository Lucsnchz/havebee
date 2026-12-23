import Foundation

/// Todo lo que Hive le pide a git. Es un protocolo para poder reemplazarlo en los tests.
/// Las llamadas bloquean: hacerlas fuera del hilo principal.
public protocol GitClient: Sendable {
    func topLevel(_ dir: String) -> String?
    /// Rama actual, o nil si HEAD está desacoplado o no es un repo. Durante un rebase, la rama que se rebasea.
    func currentBranch(_ dir: String) -> String?
    func localBranches(_ dir: String) -> [String]
    func remoteBranches(_ dir: String) -> [String]
    func worktrees(_ dir: String) -> [GitWorktree]
    func status(_ dir: String) -> GitStatus?
    func recentCommits(_ dir: String, limit: Int) -> [GitCommit]
    func diff(for change: GitChange, staged: Bool, in dir: String) -> FileDiff
    /// Todo lo que cambió desde un commit, y el diff de un archivo desde ahí.
    func changes(since base: String, in dir: String) -> BranchChanges?
    func diff(for change: GitChange, since base: String, in dir: String) -> FileDiff
    func isValidBranchName(_ name: String, in dir: String) -> Bool
    func initRepository(_ dir: String) -> CommandResult
    func createBranch(_ name: String, from base: String, in dir: String) -> CommandResult
    /// `newBranch`: crea la rama al mismo tiempo (`-b`) a partir de `base`.
    func addWorktree(at path: String, branch: String, newBranch: Bool, base: String?, in dir: String) -> CommandResult
    func removeWorktree(_ path: String, force: Bool, in dir: String) -> CommandResult
    func checkout(_ branch: String, in dir: String) -> CommandResult
    func revision(_ ref: String, in dir: String) -> String?
    func commitsNotMerged(branch: String, into base: String, in dir: String) -> Int?
    /// Cuáles de esas ramas locales ya están enteras en `base`, con su punta. Nil si git no pudo contestar.
    func branchesMerged(_ branches: [String], into base: String, in dir: String) -> [String: String]?
    /// Si una rama que ya está entera en `base` tuvo commits propios. Si no se puede saber, no.
    func hasOwnCommits(_ branch: String, tip: String, mergedInto base: String, in dir: String) -> Bool
    /// Cuándo se supo por última vez cómo está `remoteRef` en el remoto (con un fetch, un pull o un push).
    func lastFetch(_ dir: String, of remoteRef: String) -> Date?
    func deleteBranch(_ name: String, expectedTip: String, force: Bool, in dir: String) -> CommandResult

    // Requisitos nuevos: tienen una implementación por defecto (abajo) para que los clientes
    // falsos de los tests sigan compilando.

    /// Lo mismo que `currentBranch`, pero distingue «no hay rama» de «git no pudo contestar».
    func head(_ dir: String) -> GitHead
    /// `git fetch` de todos los remotos. `timeout` nil usa el de red por defecto.
    func fetch(_ dir: String, timeout: TimeInterval?) -> CommandResult
    func pull(ffOnly: Bool, in dir: String) -> CommandResult
    /// Publica la rama en su remoto (origin si no tiene uno); `setUpstream` la deja siguiéndolo.
    func push(branch: String, setUpstream: Bool, in dir: String) -> CommandResult
    /// Últimos commits de `ref` (o de HEAD si es nil).
    func recentCommits(_ dir: String, ref: String?, limit: Int) -> [GitCommit]
    func resolveConflict(path: String, using resolution: ConflictResolution, in dir: String) -> CommandResult
    /// Carpeta principal del repo, aunque `dir` sea un worktree.
    func mainWorktree(_ dir: String) -> String?
    /// Cuáles de esas rutas (relativas a `dir`) ignora git. Los archivos con seguimiento nunca cuentan.
    func ignored(paths: [String], in dir: String) -> [String]
    /// Rama por defecto del remoto principal ("origin/main"), o nil si no hay remotos.
    func defaultRemoteBranch(_ dir: String) -> String?
    /// URL del remoto principal (origin, o el primero que haya).
    func remoteURL(_ dir: String) -> String?
    func remotes(_ dir: String) -> [String]
    /// Commit vacío (el primero de un repo nuevo, por ejemplo): no incluye lo que esté preparado.
    func commitAllowEmpty(message: String, in dir: String) -> CommandResult
    /// Como `addWorktree`, eligiendo el seguimiento de la rama nueva: true `--track`, false `--no-track`, nil lo que decida git.
    func addWorktree(at path: String, branch: String, newBranch: Bool, base: String?, track: Bool?, in dir: String) -> CommandResult
    /// Como `createBranch`, eligiendo el seguimiento (ver `addWorktree`).
    func createBranch(_ name: String, from base: String, track: Bool?, in dir: String) -> CommandResult
}

extension GitClient {
    private var unavailable: CommandResult { CommandResult(status: -1, stderr: String(localized: "Esta operación de git no está disponible.")) }
    public func head(_ dir: String) -> GitHead { currentBranch(dir).map(GitHead.branch) ?? .none }
    public func revision(_ ref: String, in dir: String) -> String? { nil }
    public func changes(since base: String, in dir: String) -> BranchChanges? { nil }
    public func diff(for change: GitChange, since base: String, in dir: String) -> FileDiff { FileDiff() }
    public func commitsNotMerged(branch: String, into base: String, in dir: String) -> Int? { nil }
    public func branchesMerged(_ branches: [String], into base: String, in dir: String) -> [String: String]? { nil }
    public func hasOwnCommits(_ branch: String, tip: String, mergedInto base: String, in dir: String) -> Bool { false }
    public func lastFetch(_ dir: String, of remoteRef: String) -> Date? { nil }
    public func deleteBranch(_ name: String, expectedTip: String, force: Bool, in dir: String) -> CommandResult { unavailable }

    public func fetch(_ dir: String, timeout: TimeInterval?) -> CommandResult { unavailable }
    public func fetch(_ dir: String) -> CommandResult { fetch(dir, timeout: nil) }
    public func pull(ffOnly: Bool, in dir: String) -> CommandResult { unavailable }
    public func push(branch: String, setUpstream: Bool, in dir: String) -> CommandResult { unavailable }
    public func recentCommits(_ dir: String, ref: String?, limit: Int) -> [GitCommit] {
        ref == nil ? recentCommits(dir, limit: limit) : []
    }
    public func resolveConflict(path: String, using resolution: ConflictResolution, in dir: String) -> CommandResult { unavailable }
    public func mainWorktree(_ dir: String) -> String? { worktrees(dir).first?.path }
    public func ignored(paths: [String], in dir: String) -> [String] { [] }
    public func defaultRemoteBranch(_ dir: String) -> String? { nil }
    public func remoteURL(_ dir: String) -> String? { nil }
    public func remotes(_ dir: String) -> [String] { [] }
    public func commitAllowEmpty(message: String, in dir: String) -> CommandResult { unavailable }
    public func addWorktree(at path: String, branch: String, newBranch: Bool, base: String?, track: Bool?, in dir: String) -> CommandResult {
        addWorktree(at: path, branch: branch, newBranch: newBranch, base: base, in: dir)
    }
    public func createBranch(_ name: String, from base: String, track: Bool?, in dir: String) -> CommandResult {
        createBranch(name, from: base, in: dir)
    }
}

/// Implementación con el git del sistema.
public struct GitCLI: GitClient {
    public let executable: String
    /// Cuánto puede tardar cada tipo de llamada (las colgadas vuelven con status -2): ver `GitCallKind`.
    public let timeouts: GitTimeouts
    /// Límite de las llamadas locales.
    public var timeout: TimeInterval { timeouts.local }
    /// Límite de las que van por la red sin correr hooks (fetch) o borran muchos archivos.
    public var networkTimeout: TimeInterval { timeouts.network }
    private let runner: CommandRunning
    private let environment = ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C"]

    /// `hooksTimeout`: el de las que pueden correr hooks del usuario (push, pull, switch, worktree
    /// add, commit), mucho más amplio.
    public init(executable: String = "/usr/bin/git", runner: CommandRunning = ProcessCommandRunner(),
                timeout: TimeInterval = GitTimeouts.standard.local, networkTimeout: TimeInterval = GitTimeouts.standard.network,
                hooksTimeout: TimeInterval = GitTimeouts.standard.hooks) {
        self.executable = executable
        self.runner = runner
        self.timeouts = GitTimeouts(local: timeout, network: networkTimeout, hooks: hooksTimeout)
    }

    /// Con el límite que corresponde a la llamada según `GitCallKind`.
    @discardableResult
    public func run(_ args: [String], in dir: String, network: Bool = false) -> CommandResult {
        run(args, in: dir, timeout: timeouts.limit(for: .of(args)), network: network)
    }

    /// `network`: sin preguntas por la terminal ni por ssh (si ssh necesita una clave con
    /// contraseña, falla con un mensaje en lugar de quedar colgado).
    /// `extra`: variables para esta llamada (por ejemplo, `GIT_INDEX_FILE` para no tocar tu índice).
    @discardableResult
    public func run(_ args: [String], in dir: String, timeout limit: TimeInterval, network: Bool = false,
                    environment extra: [String: String] = [:]) -> CommandResult {
        var env = environment.merging(extra) { _, new in new }
        let inherited = ProcessInfo.processInfo.environment
        if network && inherited["GIT_SSH_COMMAND"] == nil && inherited["GIT_SSH"] == nil {
            // GIT_SSH_COMMAND le gana a core.sshCommand: se parte del que tenga el repo (una clave
            // propia con -i, por ejemplo) para no cambiar la cuenta con la que se conecta.
            let configured = run(["config", "--get", "core.sshCommand"], in: dir)
            env["GIT_SSH_COMMAND"] = Self.batchSSHCommand(configured: configured.ok ? configured.output : nil)
        }
        let r = runner.run(executable, ["-C", dir, "-c", "core.quotePath=false"] + args, cwd: nil, environment: env, timeout: limit)
        if r.timedOut {
            return CommandResult(status: r.status, stdout: r.stdout,
                                 stderr: String(localized: "git tardó demasiado: se canceló después de \(String(format: "%g", limit)) s (git \(args.first ?? ""))."))
        }
        if r.cancelled {
            return CommandResult(status: r.status, stdout: r.stdout, stderr: String(localized: "Cancelaste git \(args.first ?? "")."))
        }
        return r
    }

    public func topLevel(_ dir: String) -> String? {
        guard FileManager.default.fileExists(atPath: dir) else { return nil }
        let r = run(["rev-parse", "--show-toplevel"], in: dir)
        return r.ok && !r.output.isEmpty ? r.output : nil
    }

    public func currentBranch(_ dir: String) -> String? { head(dir).branch }

    public func head(_ dir: String) -> GitHead {
        let r = run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: dir)
        if r.ok && !r.output.isEmpty { return .branch(r.output) }
        guard FileManager.default.fileExists(atPath: dir) else { return .none }
        if let problem = GitProblem(r) { return .failed(problem) }
        // Durante un rebase HEAD queda desacoplado: la rama está en rebase-merge/head-name.
        return rebasingBranch(dir).map(GitHead.branch) ?? .none
    }

    public func localBranches(_ dir: String) -> [String] {
        lines(run(["for-each-ref", "--format=%(refname:short)", "--sort=-committerdate", "refs/heads"], in: dir))
    }

    public func remoteBranches(_ dir: String) -> [String] {
        lines(run(["for-each-ref", "--format=%(refname:short)", "--sort=-committerdate", "refs/remotes"], in: dir))
            .filter { $0.contains("/") && !$0.hasSuffix("/HEAD") }
    }

    public func worktrees(_ dir: String) -> [GitWorktree] {
        let r = run(["worktree", "list", "--porcelain"], in: dir)
        return r.ok ? GitParsing.worktrees(r.stdout) : []
    }

    public func status(_ dir: String) -> GitStatus? {
        guard FileManager.default.fileExists(atPath: dir) else { return nil }
        let r = run(["status", "--porcelain=v2", "-b", "-z"], in: dir)
        guard r.ok else { return nil }
        var status = GitParsing.statusV2(r.stdout)
        if let gitDir = gitDirectory(dir) {
            status.operation = GitParsing.operation(gitDir: gitDir, exists: { FileManager.default.fileExists(atPath: $0) })
            if status.branch == nil, status.operation == .rebase { status.branch = rebasingBranch(gitDir: gitDir) }
        }
        return status
    }

    public func recentCommits(_ dir: String, limit: Int = 8) -> [GitCommit] {
        recentCommits(dir, ref: nil, limit: limit)
    }

    public func recentCommits(_ dir: String, ref: String?, limit: Int) -> [GitCommit] {
        let r = run(["log", "-n", "\(limit)", "--format=%h%x1f%s%x1f%an%x1f%ct"] + (ref.map { [$0, "--"] } ?? []), in: dir)
        return r.ok ? GitParsing.commits(r.stdout) : []
    }

    public func diff(for change: GitChange, staged: Bool, in dir: String) -> FileDiff {
        if change.path.hasSuffix("/") {
            return FileDiff(message: String(localized: "Carpeta nueva sin seguimiento. Abrila para ver su contenido."))
        }
        let args: [String]
        if change.isUntracked {
            args = ["diff", "--no-color", "--no-index", "--", "/dev/null", change.path]
        } else if let original = change.originalPath {
            // Renombre: con las dos rutas git lo reconoce y muestra solo lo que cambió adentro.
            args = ["diff", "--no-color", "-M"] + (staged ? ["--cached"] : []) + ["--", original, change.path]
        } else if staged {
            args = ["diff", "--no-color", "--cached", "--", change.path]
        } else {
            args = ["diff", "--no-color", "--", change.path]
        }
        // `--no-index` devuelve 1 cuando hay diferencias: no es un error.
        let r = run(args, in: dir)
        if !r.ok && r.stdout.isEmpty {
            return FileDiff(message: r.errorMessage.isEmpty ? String(localized: "No pude leer el diff.") : r.errorMessage)
        }
        var diff = GitParsing.diff(r.stdout)
        if diff.lines.isEmpty && !diff.isBinary {
            if let original = change.originalPath {
                diff.message = String(localized: "Se renombró desde «\(original)» sin cambios en el contenido.")
            } else if change.isConflict {
                diff.message = String(localized: "Archivo en conflicto: una de las ramas lo borró. Elegí qué versión usar.")
            }
        }
        return diff
    }

    public func isValidBranchName(_ name: String, in dir: String) -> Bool {
        run(["check-ref-format", "--branch", name], in: dir).ok
    }

    public func revision(_ ref: String, in dir: String) -> String? {
        let result = run(["rev-parse", "--verify", "--end-of-options", ref + "^{commit}"], in: dir)
        return result.ok && !result.output.isEmpty ? result.output : nil
    }

    public func commitsNotMerged(branch: String, into base: String, in dir: String) -> Int? {
        guard let tip = revision("refs/heads/" + branch, in: dir), let baseTip = revision(base, in: dir) else { return nil }
        let result = run(["rev-list", "--count", baseTip + ".." + tip, "--"], in: dir)
        return result.ok ? Int(result.output) : nil
    }

    public func branchesMerged(_ branches: [String], into base: String, in dir: String) -> [String: String]? {
        // Una sola llamada para todas: git recorre la historia una vez, no una por rama.
        let r = run(["for-each-ref", "--merged=" + base, "--format=%(objectname) %(refname)"] + branches.map { "refs/heads/" + $0 }, in: dir)
        guard r.ok else { return nil }
        let prefix = "refs/heads/"
        return Dictionary(lines(r).compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[1].hasPrefix(prefix) else { return nil }
            return (String(parts[1].dropFirst(prefix.count)), parts[0])
        }, uniquingKeysWith: { first, _ in first })
    }

    public func hasOwnCommits(_ branch: String, tip: String, mergedInto base: String, in dir: String) -> Bool {
        let log = run(["reflog", "show", "-n", "200", "--format=%H %gs", "refs/heads/" + branch, "--"], in: dir)
        let moves = lines(log).map { line in
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            return BranchMove(commit: parts[0], note: parts.count == 2 ? parts[1] : "")
        }
        lazy var hosts = remotes(dir)
        switch BranchWork.of(branch, moves: moves, remotes: hosts, isIncluded: { run(["merge-base", "--is-ancestor", $0, tip], in: dir).ok }) {
        case .own: return true
        case .none: return false
        case .unknown:
            // Si entró con un merge, no es uno de los commits por los que pasó la principal: lo que trae es suyo.
            let history = run(["log", "--ancestry-path", "--format=%H%x1f%P%x1f%s", tip + ".." + base, "--"], in: dir)
            let prefix = (["refs/heads/"] + hosts.map { "refs/remotes/\($0)/" }).first { base.hasPrefix($0) } ?? ""
            let main = String(base.dropFirst(prefix.count))
            return history.ok && HistoryStep.cameWithMerge(tip, steps: lines(history).compactMap(HistoryStep.init),
                                                           mainNames: Set([main] + hosts.map { "\($0)/\(main)" }))
        }
    }

    public func lastFetch(_ dir: String, of remoteRef: String) -> Date? {
        guard let common = GitLayout.gitDirectories(of: dir).last.map({ URL(fileURLWithPath: $0) }) else { return nil }
        // Cada worktree anota los suyos en su propio FETCH_HEAD. Vacío es un fetch que no llegó a conectarse.
        let worktrees = common.appendingPathComponent("worktrees")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: worktrees.path)) ?? []
        let files = ([common] + names.map(worktrees.appendingPathComponent)).map { $0.appendingPathComponent("FETCH_HEAD") }
            + [common.appendingPathComponent("logs/" + remoteRef)]
        return files.compactMap { file in
            guard let info = try? FileManager.default.attributesOfItem(atPath: file.path), info[.size] as? Int ?? 0 > 0 else { return nil }
            return info[.modificationDate] as? Date
        }.max()
    }

    public func deleteBranch(_ name: String, expectedTip: String, force: Bool, in dir: String) -> CommandResult {
        guard revision("refs/heads/" + name, in: dir) == expectedTip else {
            return CommandResult(status: -1, stderr: String(localized: "La rama cambió desde la confirmación. No se borró; revisala nuevamente."))
        }
        // Git también protege ramas usadas por cualquier otro worktree.
        return run(["branch", force ? "-D" : "-d", "--", name], in: dir)
    }

    public func initRepository(_ dir: String) -> CommandResult {
        run(["init"], in: dir)
    }

    public func createBranch(_ name: String, from base: String, in dir: String) -> CommandResult {
        createBranch(name, from: base, track: nil, in: dir)
    }

    public func createBranch(_ name: String, from base: String, track: Bool?, in dir: String) -> CommandResult {
        run(["branch"] + trackFlag(track) + [name, base], in: dir)
    }

    public func addWorktree(at path: String, branch: String, newBranch: Bool, base: String?, in dir: String) -> CommandResult {
        addWorktree(at: path, branch: branch, newBranch: newBranch, base: base, track: nil, in: dir)
    }

    public func addWorktree(at path: String, branch: String, newBranch: Bool, base: String?, track: Bool?, in dir: String) -> CommandResult {
        // Corre el post-checkout del repo (y LFS): límite de hooks, no el de la red.
        if newBranch {
            return run(["worktree", "add"] + trackFlag(track) + ["-b", branch, path] + (base.map { [$0] } ?? []), in: dir)
        }
        return run(["worktree", "add", path, branch], in: dir)
    }

    public func removeWorktree(_ path: String, force: Bool, in dir: String) -> CommandResult {
        // Si la carpeta ya no existe (se borró por fuera), alcanza con olvidar esta entrada. Nunca con
        // `git worktree prune`: olvidaría también los worktrees de un disco desconectado, que quedarían rotos.
        if !FileManager.default.fileExists(atPath: path) {
            let listed = worktrees(dir)
            let entry = listed.first { samePath($0.path, path) }
            // Ya no está registrado: no hay nada que olvidar.
            if entry == nil && !listed.isEmpty { return CommandResult(status: 0) }
            let locked = entry?.isLocked == true
            if locked && !force {
                return CommandResult(status: 1, stderr: String(localized: "La carpeta del worktree no está (¿un disco desconectado?) y está bloqueado con git worktree lock."))
            }
            // git acepta `worktree remove` con la carpeta faltante y toca solo esa entrada; bloqueado, con -f -f.
            return run(["worktree", "remove"] + (locked ? ["-f", "-f"] : []) + [entry?.path ?? path], in: dir)
        }
        var flags: [String] = []
        if force {
            // Un worktree bloqueado (`git worktree lock`) necesita el --force dos veces.
            let locked = worktrees(dir).contains { $0.isLocked && samePath($0.path, path) }
            flags = locked ? ["-f", "-f"] : ["--force"]
        }
        return run(["worktree", "remove"] + flags + [path], in: dir)
    }

    public func checkout(_ branch: String, in dir: String) -> CommandResult {
        // `switch` nunca toca archivos: con `checkout docs` y una carpeta docs/, git no sabe qué querés.
        // Si la rama solo existe en un remoto, la crea siguiéndolo. Corre el post-checkout del repo (y
        // LFS): cortarlo a mitad de camino dejaría el árbol mezclado entre las dos ramas.
        run(["switch", branch], in: dir)
    }

    public func fetch(_ dir: String, timeout limit: TimeInterval?) -> CommandResult {
        let args = ["fetch", "--all", "--prune", "--quiet"]
        return run(args, in: dir, timeout: limit ?? timeouts.limit(for: .of(args)), network: true)
    }

    public func pull(ffOnly: Bool, in dir: String) -> CommandResult {
        // Puede correr post-merge: límite de hooks (y se puede cancelar desde la UI). `--prune`, como al traer
        // cambios: así se sabe qué ramas ya no están en el remoto.
        run(["pull", "--quiet", "--prune"] + (ffOnly ? ["--ff-only"] : ["--no-rebase"]), in: dir, network: true)
    }

    public func push(branch: String, setUpstream: Bool, in dir: String) -> CommandResult {
        let configured = run(["config", "--get", "branch.\(branch).remote"], in: dir).output
        guard let remote = configured.isEmpty || configured == "." ? primaryRemote(dir) : configured else {
            // Si lo cancelaste mientras buscaba el remoto, no es que no haya remotos.
            if ProcessCommandRunner.cancelsWithTask && Task.isCancelled {
                return CommandResult(status: CommandResult.cancelledStatus, stderr: String(localized: "Cancelaste git push."))
            }
            return CommandResult(status: -1, stderr: String(localized: "El repo no tiene remotos."))
        }
        // Un pre-push que corre la suite de tests tarda minutos: límite de hooks (y se puede cancelar).
        return run(["push", "--quiet"] + (setUpstream ? ["-u"] : []) + [remote, branch], in: dir, network: true)
    }

    public func resolveConflict(path: String, using resolution: ConflictResolution, in dir: String) -> CommandResult {
        switch resolution {
        case .ours, .theirs:
            let side = resolution == .ours ? "--ours" : "--theirs"
            let picked = run(["checkout", side, "--", path], in: dir)
            if !picked.ok {
                // Esa versión no existe (ese lado borró el archivo): quedarse con ella es borrarlo.
                guard picked.errorMessage.contains("does not have") else { return picked }
                return run(["rm", "--quiet", "--", path], in: dir)
            }
            return run(["add", "-A", "--", path], in: dir)
        case .markResolved:
            return run(["add", "-A", "--", path], in: dir)
        }
    }

    public func mainWorktree(_ dir: String) -> String? {
        worktrees(dir).first?.path
    }

    public func ignored(paths: [String], in dir: String) -> [String] {
        var result: [String] = []
        // Las rutas van como argumentos, de a tandas, para no pasarnos del límite del sistema.
        var start = 0
        while start < paths.count {
            let chunk = Array(paths[start..<min(start + 200, paths.count)])
            start += 200
            // (-z solo va con --stdin, y el runner no tiene entrada: las rutas raras vienen entre comillas.)
            switch checkIgnore(chunk, in: dir) {
            case .found(let found):
                result += found
            case .failed where chunk.count > 1:
                // Una ruta mala no tiene que dejar afuera a las demás: de a una, salteando las que fallan.
                for path in chunk {
                    if case .found(let found) = checkIgnore([path], in: dir) { result += found }
                }
            case .failed, .timedOut:
                continue
            }
        }
        return result
    }

    public func defaultRemoteBranch(_ dir: String) -> String? {
        guard let remote = primaryRemote(dir) else { return nil }
        let head = run(["symbolic-ref", "--quiet", "--short", "refs/remotes/\(remote)/HEAD"], in: dir)
        if head.ok && !head.output.isEmpty { return head.output }
        let known = Set(remoteBranches(dir))
        return ["main", "master", "develop", "trunk"].map { "\(remote)/\($0)" }.first(where: known.contains)
    }

    public func remoteURL(_ dir: String) -> String? {
        guard let remote = primaryRemote(dir) else { return nil }
        let r = run(["remote", "get-url", remote], in: dir)
        return r.ok && !r.output.isEmpty ? r.output : nil
    }

    public func remotes(_ dir: String) -> [String] {
        lines(run(["remote"], in: dir))
    }

    /// Las URLs de los remotos, `origin` primero.
    public func remoteURLs(in directory: String) -> [String] {
        let r = run(["config", "--get-regexp", #"^remote\..*\.url$"#], in: directory)
        guard r.ok else { return [] }
        var pairs: [(name: String, url: String)] = []
        for line in r.output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let name = parts[0].dropFirst("remote.".count).dropLast(".url".count)
            pairs.append((String(name), parts[1]))
        }
        return pairs.sorted { ($0.name == "origin" ? 0 : 1, $0.name) < ($1.name == "origin" ? 0 : 1, $1.name) }.map(\.url)
    }

    public func commitAllowEmpty(message: String, in dir: String) -> CommandResult {
        // --only sin rutas: el commit sale vacío aunque haya archivos preparados, que siguen preparados.
        run(["commit", "--quiet", "--allow-empty", "--only", "-m", message], in: dir)
    }

    // MARK: - Auxiliares

    /// GIT_SSH_COMMAND para las llamadas de red. Sin core.sshCommand, ssh con BatchMode; con uno que
    /// es ssh («ssh -i ~/.ssh/trabajo»), ese mismo más BatchMode; con otro programa, nil (se respeta tal cual).
    public static func batchSSHCommand(configured: String?) -> String? {
        let command = configured?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !command.isEmpty else { return "ssh -o BatchMode=yes" }
        let program = command.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        guard program == "ssh" || program.hasSuffix("/ssh") else { return nil }
        return command + " -o BatchMode=yes"
    }

    private enum CheckIgnoreResult { case found([String]), failed, timedOut }

    /// `git check-ignore` de una tanda. Falla entera si una ruta está adentro de un submódulo, por ejemplo.
    private func checkIgnore(_ paths: [String], in dir: String) -> CheckIgnoreResult {
        let r = run(["check-ignore", "--"] + paths, in: dir)
        // 0: alguno está ignorado; 1: ninguno; otro: error.
        switch r.status {
        case 0: return .found(r.stdout.split(separator: "\n").map { GitParsing.unquotePath(String($0)) }.filter { !$0.isEmpty })
        case 1: return .found([])
        default: return r.timedOut ? .timedOut : .failed
        }
    }

    /// origin si existe; si no, el primer remoto.
    private func primaryRemote(_ dir: String) -> String? {
        let all = remotes(dir)
        return all.contains("origin") ? "origin" : all.first
    }

    private func trackFlag(_ track: Bool?) -> [String] {
        switch track {
        case true?: ["--track"]
        case false?: ["--no-track"]
        case nil: []
        }
    }

    /// Carpeta de git de `dir`: `.git` si es una carpeta, lo que apunta si es un archivo (worktrees)
    /// y, si `dir` es una subcarpeta, lo que diga git.
    private func gitDirectory(_ dir: String) -> String? {
        let dotGit = (dir as NSString).appendingPathComponent(".git")
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: dotGit, isDirectory: &isDir) {
            if isDir.boolValue { return dotGit }
            if let text = try? String(contentsOfFile: dotGit, encoding: .utf8),
               let pointer = GitParsing.gitDirPointer(text, relativeTo: dir) { return pointer }
        }
        let r = run(["rev-parse", "--absolute-git-dir"], in: dir)
        return r.ok && !r.output.isEmpty ? r.output : nil
    }

    private func rebasingBranch(_ dir: String) -> String? {
        // Una carpeta que ya no existe no está en un rebase: sin otro proceso de git (load() lo llama
        // en el hilo principal para cada proyecto).
        guard FileManager.default.fileExists(atPath: dir), let gitDir = gitDirectory(dir) else { return nil }
        return rebasingBranch(gitDir: gitDir)
    }

    private func rebasingBranch(gitDir: String) -> String? {
        for folder in ["rebase-merge", "rebase-apply"] {
            let file = ((gitDir as NSString).appendingPathComponent(folder) as NSString).appendingPathComponent("head-name")
            if let text = try? String(contentsOfFile: file, encoding: .utf8), let name = GitParsing.rebaseHeadName(text) {
                return name
            }
        }
        return nil
    }

    private func lines(_ r: CommandResult) -> [String] {
        guard r.ok else { return [] }
        return r.stdout.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }
}
