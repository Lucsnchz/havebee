import Foundation

/// Estado que vio la persona antes de confirmar. Se compara otra vez después de detener los procesos.
public struct WorktreeRemovalReview: Equatable, Sendable {
    public var branch: String
    public var tip: String?
    public var base: String?
    public var baseTip: String?
    public var unmergedCount: Int?
    /// Su rama remota ya no existe.
    public var remoteGone: Bool
    /// Está en el remoto con todos sus commits: puede haber un MR que ya la integró.
    public var published: Bool
    public var changes: [GitChange]
    public var operation: GitOperation?
    public var locked: Bool
    public var valid: Bool
    public var protectedBranch: Bool

    public var needsForce: Bool { !changes.isEmpty || locked }
    public var canDeleteBranch: Bool { valid && tip != nil && !protectedBranch && operation == nil }
    public func needsTypedName(deleteBranch: Bool) -> Bool { deleteBranch || needsForce }

    public static func inspect(branch: String, path: String, repo: String, git: GitClient) -> Self {
        let trees = git.worktrees(repo)
        let entry = trees.first { samePath($0.path, path) }
        let status = git.status(path)
        let main = MainBranch.find(local: git.localBranches(repo), remote: git.remoteBranches(repo), defaultRemote: git.defaultRemoteBranch(repo))
        // Contra tu copia y contra lo que trajiste del remoto: un MR mergeado llega primero a esta última.
        let bases = [main?.localRef, main?.remoteRef].compactMap(\.self)
            .map { (ref: $0, unmerged: git.commitsNotMerged(branch: branch, into: $0, in: repo)) }
        let base = bases.min { $0.unmerged ?? .max < $1.unmerged ?? .max }
        let isMissing = !FileManager.default.fileExists(atPath: path)
        return Self(branch: branch, tip: git.revision("refs/heads/" + branch, in: repo), base: base?.ref,
                    baseTip: base.flatMap { git.revision($0.ref, in: repo) }, unmergedCount: base?.unmerged,
                    remoteGone: status?.upstreamGone == true,
                    published: status.map { RemoteHost.isPublished(branch: branch, upstream: $0.upstream, gone: $0.upstreamGone, ahead: $0.ahead) } ?? false,
                    changes: status?.changes ?? [], operation: status?.operation, locked: entry?.isLocked == true,
                    valid: !samePath(path, repo) && (entry?.branch == branch || (entry == nil && isMissing))
                        && (isMissing || (status != nil && status?.branch == branch)),
                    protectedBranch: MainBranch.isProtected(branch, main: main?.name))
    }

    public var baseLabel: String { base?.replacingOccurrences(of: "refs/heads/", with: "").replacingOccurrences(of: "refs/remotes/", with: "") ?? "main" }

    public var mergeSummary: String {
        if let unmergedCount {
            if unmergedCount > 0, remoteGone {
                return unmergedCount == 1
                    ? String(localized: "No pude comprobar si está en \(baseLabel): su commit no figura, pero la rama remota ya no existe. Pasa cuando el MR junta los commits en uno (squash). Fijate antes de borrar la rama.")
                    : String(localized: "No pude comprobar si está en \(baseLabel): sus \(unmergedCount) commits no figuran, pero la rama remota ya no existe. Pasa cuando el MR junta los commits en uno (squash). Fijate antes de borrar la rama.")
            }
            if unmergedCount > 0, published {
                return unmergedCount == 1
                    ? String(localized: "1 commit no figura en \(baseLabel). Puede que el MR lo haya integrado como otro commit (squash) o que falte integrarlo: fijate antes de borrar la rama.")
                    : String(localized: "\(unmergedCount) commits no figuran en \(baseLabel). Puede que el MR los haya juntado en uno (squash) o que falte integrarlos: fijate antes de borrar la rama.")
            }
            return unmergedCount == 0 ? String(localized: "Todos los commits están integrados en \(baseLabel).")
                : unmergedCount == 1 ? String(localized: "1 commit sin integrar en \(baseLabel). Si borrás la rama podés perder ese trabajo.")
                : String(localized: "\(unmergedCount) commits sin integrar en \(baseLabel). Si borrás la rama podés perder ese trabajo.")
        }
        return String(localized: "No pude comprobar si está integrada en main. Borrar la rama puede dejar commits sin una referencia.")
    }
}
