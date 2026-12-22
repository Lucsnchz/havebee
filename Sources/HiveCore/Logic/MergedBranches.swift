import Foundation

/// La rama principal de un repo, y dónde está: la que trajiste del remoto y tu copia.
public struct MainBranch: Equatable, Sendable {
    public var name: String
    /// «refs/remotes/origin/main», si hay remoto.
    public var remoteRef: String?
    /// «refs/heads/main», si tenés una copia.
    public var localRef: String?

    /// `defaultRemote`: la rama por defecto del remoto («origin/main»). Nil si no se sabe cuál es.
    public static func find(local: [String], remote: [String], defaultRemote: String?) -> MainBranch? {
        let parts = defaultRemote?.split(separator: "/", maxSplits: 1).map(String.init) ?? []
        let host = parts.first ?? "origin"
        for name in parts.dropFirst() + ["main", "master"] {
            let main = MainBranch(name: name, remoteRef: remote.contains("\(host)/\(name)") ? "refs/remotes/\(host)/\(name)" : nil,
                                  localRef: local.contains(name) ? "refs/heads/\(name)" : nil)
            if main.remoteRef != nil || main.localRef != nil { return main }
        }
        return nil
    }

    /// No se ofrece terminarla ni se puede borrar.
    public static func isProtected(_ branch: String, main: String?) -> Bool { ["main", "master", main].contains(branch) }
}

/// Qué ramas de un proyecto ya están en la principal, para ofrecer terminarlas. Compara con lo último que
/// trajiste del remoto: no se conecta.
public struct MergedBranches: Equatable, Sendable {
    public enum Mark: Equatable, Sendable {
        /// Todos sus commits están en la principal.
        case merged
        /// Están en tu copia de la principal, pero no en la que trajiste del remoto.
        case mergedLocally
        /// Sus commits no figuran, pero su rama remota ya no existe: un MR que los junta en uno (squash) deja
        /// lo mismo que uno que se cerró sin mergear.
        case unverified
    }

    /// «main»
    public var main: String
    public var marks: [String: Mark]
    /// Cuándo trajiste cambios por última vez. Nil sin remoto o si no se sabe.
    public var lastFetch: Date?
    /// Si cada rama integrada tuvo commits propios, por rama y punta: no cambia, así que se lee una vez.
    var work: [String: Bool]

    public init(main: String, marks: [String: Mark] = [:], lastFetch: Date? = nil) {
        self.main = main
        self.marks = marks
        self.lastFetch = lastFetch
        work = [:]
    }

    /// Lo último que trajiste es de hace más de un día: pudo haber MR mergeados que acá no figuran.
    public func isStale(now: Date) -> Bool { lastFetch.map { now.timeIntervalSince($0) > 86_400 } ?? false }

    /// Lee git (fuera del hilo principal). `known`: las ramas del repo. `gone`: las que perdieron su rama remota.
    /// `previous`: la lectura anterior. Nil si no se sabe cuál es la principal o git no pudo contestar.
    public static func inspect(repo: String, branches: [String], known: RepositoryBranches, gone: Set<String>,
                               previous: MergedBranches?, git: GitClient) -> MergedBranches? {
        guard let main = MainBranch.find(local: known.local, remote: known.remote, defaultRemote: git.defaultRemoteBranch(repo)) else { return nil }
        let local = Set(known.local)
        let candidates = branches.filter { local.contains($0) && !MainBranch.isProtected($0, main: main.name) }
        var result = MergedBranches(main: main.name)
        if let remoteRef = main.remoteRef { result.lastFetch = git.lastFetch(repo, of: remoteRef) }
        guard !candidates.isEmpty else { return result }

        /// Marca las que están enteras en `ref`. Devuelve todas las que figuran ahí, o nil si git falló.
        func mark(_ names: [String], in ref: String, as mark: Mark) -> Set<String>? {
            guard let tips = git.branchesMerged(names, into: ref, in: repo) else { return nil }
            for (name, tip) in tips where name != main.name {
                let key = "\(name) \(tip)"
                let worked = previous?.work[key] ?? git.hasOwnCommits(name, tip: tip, mergedInto: ref, in: repo)
                result.work[key] = worked
                if worked { result.marks[name] = mark }
            }
            return Set(tips.keys)
        }

        var found: Set<String> = []
        if let remoteRef = main.remoteRef {
            guard let published = mark(candidates + (main.localRef == nil ? [] : [main.name]), in: remoteRef, as: .merged) else { return nil }
            found = published
        }
        // Si tu copia ya está entera en el remoto, no tiene nada que él no tenga.
        if let localRef = main.localRef, !found.contains(main.name) {
            let rest = candidates.filter { !found.contains($0) }
            guard let merged = rest.isEmpty ? [] : mark(rest, in: localRef, as: main.remoteRef == nil ? .merged : .mergedLocally) else { return nil }
            found.formUnion(merged)
        }
        for name in candidates where gone.contains(name) && !found.contains(name) { result.marks[name] = .unverified }
        return result
    }
}
