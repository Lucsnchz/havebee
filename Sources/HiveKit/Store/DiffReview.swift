import Foundation
import HiveCore
import Observation

/// Los comentarios que vas juntando sobre los cambios de una carpeta, hasta mandarlos. Vive en el store y no en
/// la hoja: así podés cerrarla para contestarle un permiso a la IA y seguir después.
@MainActor
@Observable
final class DiffReview {
    /// Dónde va el comentario que estás escribiendo.
    struct Draft: Equatable {
        /// El del comentario que estás editando, o uno nuevo.
        let id: UUID
        let path: String
        let staged: Bool
        let lines: [DiffLine]
    }

    private(set) var comments: [DiffComment] = []
    private(set) var draft: Draft?
    /// Lo que llevás escrito. Aparte de `draft`: cambia con cada tecla, y solo lo miran el campo y la barra de abajo.
    var note = ""
    /// La sesión elegida en «Para». Queda fija mientras la hoja está abierta, aunque se vaya a otra carpeta.
    var recipient: UUID?
    /// Los que quedaron escritos en una sesión sin el Enter, porque pidió permiso o se pausó justo antes: mandarlos
    /// de nuevo ahí los haría llegar dos veces. Lo tiene que saber también la hoja que abras después de contestarle.
    private(set) var written: (session: UUID, comments: Set<UUID>)?

    private var draftComment: DiffComment? {
        guard let draft, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return DiffComment(id: draft.id, path: draft.path, staged: draft.staged, lines: draft.lines, note: note)
    }

    /// Todos, con el que estás escribiendo.
    var all: [DiffComment] {
        guard let new = draftComment else { return comments }
        return comments.contains { $0.id == new.id } ? comments.map { $0.id == new.id ? new : $0 } : comments + [new]
    }

    /// Hay un comentario empezado y todavía sin texto: se puede cerrar sin perder nada.
    var hasBlankDraft: Bool { draft != nil && draftComment == nil }

    /// Empieza un comentario. Si estabas escribiendo otro, lo guarda.
    func start(path: String, staged: Bool, lines: [DiffLine]) {
        guard !lines.isEmpty else { return }
        saveDraft()
        draft = Draft(id: UUID(), path: path, staged: staged, lines: lines)
    }

    /// Cambia las líneas del que estás escribiendo, sin tocar el texto.
    func reselect(_ lines: [DiffLine]) {
        guard let draft, !lines.isEmpty else { return }
        self.draft = Draft(id: draft.id, path: draft.path, staged: draft.staged, lines: lines)
    }

    func edit(_ id: UUID) {
        saveDraft()
        guard let comment = comments.first(where: { $0.id == id }) else { return }
        draft = Draft(id: id, path: comment.path, staged: comment.staged, lines: comment.lines)
        note = comment.note
    }

    /// Agrega el que estás escribiendo a la lista. Uno vacío se descarta (si editabas, queda el de antes).
    func saveDraft() {
        comments = all
        cancelDraft()
    }

    func cancelDraft() {
        draft = nil
        note = ""
    }

    func markWritten(in session: UUID) { written = (session, Set(comments.map(\.id))) }

    func remove(_ ids: Set<UUID>) {
        comments.removeAll { ids.contains($0.id) }
        written?.comments.subtract(ids)
        if written?.comments.isEmpty == true { written = nil }
        if let draft, ids.contains(draft.id) { cancelDraft() }
    }
}

extension AppStore {
    func diffReview(for directory: String) -> DiffReview {
        if let review = diffReviews[directory] { return review }
        let review = DiffReview()
        diffReviews[directory] = review
        return review
    }

    /// Los comentarios sin mandar de una carpeta. Si ya la borraste, no hay nada que mandar.
    func unsentDiffComments(in directory: String) -> Int {
        guard let count = diffReviews[directory]?.all.count, count > 0, FileManager.default.fileExists(atPath: directory) else { return 0 }
        return count
    }

    var unsentDiffComments: Int { diffReviews.keys.reduce(0) { $0 + unsentDiffComments(in: $1) } }

    /// Las IA a las que se les puede mandar un comentario sobre los cambios de una carpeta: las que trabajan ahí,
    /// aunque estén cerradas. Primero la que tenés abierta, después las que corren y, entre esas, la más reciente.
    /// Gemini no: no avisa cuando pide permiso, y el Enter podría aprobarlo.
    func diffRecipients(in directory: String) -> [Session] {
        var found: [(session: Session, rank: Int)] = []
        for project in projects {
            for branch in project.branches {
                for session in branch.activeSessions where session.kind.reportsConversation && session.sentAway == nil && session.elsewhere == nil {
                    let runs = runtimes[session.id]?.isRunning == true
                    guard runs || isActive(branch, in: project),
                          samePath(agentDrift(session.id)?.directory ?? project.directory(for: branch), directory) else { continue }
                    found.append((session, selection == .session(session.id) ? 0 : runs ? 1 : 2))
                }
            }
        }
        return found.sorted { ($0.rank, $1.session.recency) < ($1.rank, $0.session.recency) }.map(\.session)
    }
}
