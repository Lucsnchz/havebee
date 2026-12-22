import Foundation

/// Un movimiento de una rama anotado por git en su reflog: a qué commit pasó y por qué.
public struct BranchMove: Equatable, Sendable {
    public let commit: String
    public let note: String

    public init(commit: String, note: String) {
        self.commit = commit
        self.note = note
    }
}

/// Si en una rama se trabajó alguna vez. Una recién creada también tiene «todo en main», y ofrecer terminarla
/// sería absurdo: se distingue por cómo se fue moviendo.
public enum BranchWork: Equatable, Sendable {
    /// Lo que tiene incluye commits hechos en ella.
    case own
    /// Nunca salió de los commits de otra.
    case none
    /// No quedó anotado: vino del remoto, o git ya borró el registro (lo guarda unos 90 días).
    case unknown

    /// `moves`: del más nuevo al más viejo. `remotes`: los del repo («origin»). `isIncluded`: si la rama todavía
    /// contiene ese commit.
    public static func of(_ branch: String, moves: [BranchMove], remotes: @autoclosure () -> [String], isIncluded: (String) -> Bool) -> BranchWork {
        // Después de un reset, lo anterior pudo quedar afuera.
        var wasReset = false
        for move in moves {
            let note = move.note
            for start in ["branch: Created from ", "branch: Reset to "] where note.hasPrefix(start) {
                // La copia local de una rama del remoto: el trabajo lo hizo otro, o vos en otra computadora.
                let origin = String(note.dropFirst(start.count))
                let isCopy = origin.hasSuffix("/" + branch) && remotes().contains { ["\($0)/\(branch)", "refs/remotes/\($0)/\(branch)"].contains(origin) }
                return isCopy ? .unknown : .none
            }
            if note.hasPrefix("reset: ") { wasReset = true }
            guard isCommit(move), !wasReset || isIncluded(move.commit) else { continue }
            return .own
        }
        return .unknown
    }

    private static func isCommit(_ move: BranchMove) -> Bool {
        // «rebase (finish): refs/heads/x onto <commit>»: si quedó justo ahí, no llevó nada propio.
        if let onto = move.note.range(of: "(finish): refs/heads/"), let target = move.note[onto.upperBound...].range(of: " onto ") {
            return move.note[target.upperBound...] != move.commit
        }
        return ["commit", "cherry-pick", "revert", "am"].contains { move.note.hasPrefix($0 + ":") || move.note.hasPrefix($0 + " (") }
    }
}

/// Un commit de la historia de la principal, con sus padres.
public struct HistoryStep: Equatable, Sendable {
    public let commit: String
    public let parents: [String]
    public let subject: String

    /// Una línea de `git log --format=%H%x1f%P%x1f%s`.
    public init?(line: String) {
        let parts = line.split(separator: "\u{1f}", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return nil }
        (commit, parents, subject) = (parts[0], parts[1].split(separator: " ").map(String.init), parts[2])
    }

    /// Si `tip` entró a la principal con el merge de una rama, y no como uno de los commits por los que ella pasó.
    /// `steps`: lo que hay desde `tip` hasta la principal, que va primera. `mainNames`: cómo la nombra un merge
    /// («main», «origin/main»).
    public static func cameWithMerge(_ tip: String, steps: [HistoryStep], mainNames: Set<String>) -> Bool {
        let known = Dictionary(steps.map { ($0.commit, $0) }, uniquingKeysWith: { first, _ in first })
        var current = steps.first
        while let step = current {
            guard let next = step.parents.first(where: { $0 == tip || known[$0] != nil }) else { return false }
            // Un `git pull` junta la principal consigo misma: la del remoto queda como segundo padre, y sigue por ahí.
            if next != step.parents.first, step.mergedBranch.map(mainNames.contains) != true { return true }
            current = known[next]
        }
        return false
    }

    /// La rama que nombra el mensaje que pone git en un merge.
    private var mergedBranch: String? {
        for start in ["Merge branch '", "Merge remote-tracking branch '"] where subject.hasPrefix(start) {
            return subject.dropFirst(start.count).split(separator: "'").first.map(String.init)
        }
        return nil
    }
}
