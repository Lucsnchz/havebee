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

    /// `moves`: del más nuevo al más viejo. `isIncluded`: si la rama todavía contiene ese commit.
    public static func of(_ branch: String, moves: [BranchMove], isIncluded: (String) -> Bool) -> BranchWork {
        // Después de un reset, lo anterior pudo quedar afuera.
        var wasReset = false
        for move in moves {
            let note = move.note
            if note.hasPrefix("branch: Created from ") || note.hasPrefix("branch: Reset to ") {
                // La copia local de una rama del remoto: el trabajo lo hizo otro, o vos en otra computadora.
                return note.hasSuffix("/" + branch) ? .unknown : .none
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
