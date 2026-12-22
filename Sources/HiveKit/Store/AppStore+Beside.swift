import Foundation
import HiveCore

/// Dos sesiones, una al lado de la otra. La elegida (`selection`) es siempre la que tiene el teclado: de ella hablan
/// la barra de arriba, los atajos, los paneles y la barra de abajo. El par solo dice cuál más se ve.
extension AppStore {
    /// Las dos sesiones abiertas, si la elegida está con otra al lado.
    var openPair: SessionPair? {
        guard case .session(let id)? = selection, let project = currentProjectId, let pair = pairs[project], pair.contains(id) else { return nil }
        return pair
    }

    /// Las sesiones que se ven: la elegida y, si entra, la de al lado.
    var shownSessions: [UUID] {
        guard case .session(let id)? = selection else { return [] }
        return [id] + (pairFits ? openPair?.other(than: id).map { [$0] } ?? [] : [])
    }

    /// Si puede ir al lado de la sesión abierta: tiene que ser otra del mismo proyecto.
    func canViewBeside(_ id: UUID) -> Bool {
        guard case .session(let open)? = selection, open != id, let project = sessionContext(open)?.project else { return false }
        return project.canShow(SessionPair(left: open, right: id))
    }

    /// ⌥clic en una pestaña o «Ver al lado»: a la derecha de la abierta, o en el lugar de la que estaba al lado. El
    /// teclado se queda donde estaba. Repetirlo en la de al lado cierra su panel.
    func viewBeside(_ id: UUID) {
        guard canViewBeside(id), case .session(let open)? = selection, let project = currentProjectId else { return select(.session(id)) }
        if openPair?.contains(id) == true { return closeBeside(keeping: open) }
        let pair = openPair.flatMap { pair in pair.other(than: open).map { pair.replacing($0, with: id) } }
        show(pair ?? SessionPair(left: open, right: id), in: project)
    }

    /// ⌘D: pone otra sesión al lado (la que habías cerrado, o la última que usaste) o cierra el panel que no tiene el
    /// teclado.
    func toggleBeside() {
        guard case .session(let open)? = selection, let project = sessionContext(open)?.project else { return }
        if openPair != nil { return closeBeside(keeping: open) }
        guard project.canShowBeside(open) else { return showNotice(String(localized: "Esta sesión está en otra computadora: no puede ir con otra al lado")) }
        if let closed = closedPairs[project.id], closed.contains(open), project.canShow(closed) {
            show(closed, in: project.id)
        } else if let other = project.sessionToShowBeside(open) {
            show(SessionPair(left: open, right: other), in: project.id)
        } else {
            showNotice(String(localized: "No hay otra sesión en «\(project.name)» para ver al lado"))
        }
    }

    /// Cierra el otro panel y `id` queda a todo el ancho. La que se cierra sigue abierta en su pestaña.
    func closeBeside(keeping id: UUID) {
        guard let pair = openPair, pair.contains(id), let project = currentProjectId else { return }
        closedPairs[project] = pair
        lastSessionByProject[project] = id
        var pairs = pairs
        pairs[project] = nil
        navigate(to: .session(id), pairs: pairs)
    }

    /// La ✕ del segundo panel: queda el de la izquierda, con el teclado.
    func closeSecondPane() {
        guard let left = openPair?.left else { return }
        let moved = selection != .session(left)
        closeBeside(keeping: left)
        if moved { requestTerminalFocus(left) }
    }

    /// Le pasa el teclado al otro panel (⌥⌘← y ⌥⌘→, o la franja del que no entra).
    func focusPane(_ side: SessionPair.Side) {
        guard let id = openPair?[side] else { return }
        select(.session(id))
        requestTerminalFocus(id)
    }

    /// Un clic en una pestaña o en una fila del árbol. Con dos a la vista es elegir un panel: le pasa el teclado aunque estés
    /// en un campo de texto.
    func openByClick(_ id: UUID) {
        select(.session(id))
        if openPair != nil { requestTerminalFocus(id) }
    }

    private func show(_ pair: SessionPair, in project: UUID) {
        pairs[project] = pair
        scheduleSave()
    }

    /// El par del proyecto con `id` adentro: elegir una tercera la pone en el panel que tenía el teclado.
    func pairSeating(_ id: UUID, in project: Project) -> SessionPair? {
        guard let pair = pairs[project.id], !pair.contains(id), project.canShowBeside(id) else { return pairs[project.id] }
        let keyboard = lastSessionByProject[project.id].flatMap(pair.side)
        return pair.replacing(pair[keyboard ?? .right], with: id)
    }

    /// La de al lado, si la abierta se va (`gone`) y ella se queda.
    func besideSurvivor(removing gone: some Sequence<UUID>) -> UUID? {
        guard case .session(let id)? = selection, gone.contains(id), let other = openPair?.other(than: id), !gone.contains(other) else { return nil }
        return other
    }

    /// Un par dura mientras las dos estén para verse: si una se archiva, se quita o se va a otra computadora, queda
    /// la otra sola.
    func dropBrokenPairs() {
        guard !pairs.isEmpty else { return }
        let kept = pairs.filter { id, pair in project(id)?.canShow(pair) == true }
        if kept.count != pairs.count { pairs = kept }
    }
}
