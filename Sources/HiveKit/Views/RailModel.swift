import AppKit
import HiveCore
import Observation
import SwiftUI

/// Dónde está cada ícono del riel y cuál tiene el puntero encima: de ese se ve el nombre, enseguida.
@MainActor
@Observable
final class RailModel {
    enum Item: Hashable {
        case home
        case project(UUID)
    }

    /// El cartelito: de qué ícono es y dónde está ese ícono en la vista.
    struct Label: Equatable {
        let item: Item
        let frame: CGRect
    }

    struct Row: Equatable {
        var frame: CGRect
        /// Está en la lista que se desplaza: cuenta solo mientras se ve.
        var isListed: Bool
    }

    /// El espacio de la vista compacta entera, donde se miden los íconos y el puntero.
    nonisolated static let space = "compacta"
    /// Lo más que separa a un ícono del siguiente (del Inicio al primer proyecto, con su divisor).
    static let gap: CGFloat = 30

    private(set) var label: Label?
    @ObservationIgnored private(set) var rows: [Item: Row] = [:]
    /// Lo que se ve de la lista de proyectos.
    @ObservationIgnored private var viewport = CGRect.infinite
    @ObservationIgnored private var pointer: CGPoint?
    /// El que tenía el puntero encima cuando cambiaste de lugar: su nombre no te tapa lo que abriste.
    @ObservationIgnored private var seen: Item?

    func place(_ item: Item, _ frame: CGRect, isListed: Bool) {
        rows[item] = Row(frame: frame, isListed: isListed)
        update()
    }

    func remove(_ item: Item) {
        rows[item] = nil
        update()
    }

    func showList(_ frame: CGRect) {
        viewport = frame
        update()
    }

    /// El puntero se movió sobre el riel, o salió (nil).
    func hover(_ point: CGPoint?) {
        pointer = point
        update()
    }

    /// Abriste algo, con un clic o con el teclado. El nombre vuelve al pasar por otro ícono.
    func navigated() {
        seen = label?.item ?? seen
        update()
    }

    /// Se abrió un menú, o te fuiste a otra ventana o a otra aplicación. Vuelve cuando muevas el puntero.
    func hide() {
        hover(nil)
    }

    private func update() {
        let next = item(at: pointer).flatMap { item in rows[item].map { Label(item: item, frame: $0.frame) } }
        if next?.item != seen { seen = nil }
        let shown = seen == nil ? next : nil
        // Solo si cambió: mover el puntero adentro de un ícono no redibuja nada.
        if label != shown { label = shown }
    }

    private func item(at point: CGPoint?) -> Item? {
        guard let point else { return nil }
        let visible = rows.mapValues { $0.isListed ? $0.frame.intersection(viewport) : $0.frame }.filter { !$0.value.isEmpty }
        if let hit = visible.first(where: { $0.value.contains(point) }) { return hit.key }
        // En el hueco entre dos íconos sigue el nombre del que dejaste: al pasar de uno a otro no parpadea.
        guard let last = label?.item ?? seen,
              let above = visible.filter({ $0.value.maxY <= point.y }).max(by: { $0.value.maxY < $1.value.maxY }),
              let below = visible.filter({ $0.value.minY >= point.y }).min(by: { $0.value.minY < $1.value.minY }),
              [above.key, below.key].contains(last), below.value.minY - above.value.maxY <= Self.gap else { return nil }
        return last
    }
}

extension View {
    /// Un ícono del riel: le dice al modelo dónde está.
    func railRow(_ item: RailModel.Item, in rail: RailModel, isListed: Bool = false) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(RailModel.space)) } action: {
            rail.place(item, $0, isListed: isListed)
        }
        .onDisappear { rail.remove(item) }
    }
}

/// El nombre y el estado del ícono que tiene el puntero encima, a su derecha. Va por encima de las pestañas y de
/// la terminal, y no recibe clics.
struct RailLabelView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let rail: RailModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let label = rail.label, let (name, status, shortcut) = text(label.item) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        Text(name)
                            .fontWeight(.semibold)
                            .truncationMode(.middle)
                        if let shortcut {
                            Text(shortcut)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(HiveFont.body)
                    Text(status)
                        .font(HiveFont.secondary)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .hiveFloating(in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(maxWidth: 360, alignment: .leading)
                .frame(height: label.frame.height)
                .offset(x: label.frame.maxX + 6, y: label.frame.minY)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Aparece y se va suave; de un ícono al otro cambia en el momento.
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: rail.label == nil)
        .allowsHitTesting(false)
        // Cada ícono ya lo dice.
        .accessibilityHidden(true)
    }

    private func text(_ item: RailModel.Item) -> (name: String, status: String, shortcut: String?)? {
        switch item {
        case .home:
            let activity = store.activity(of: store.projects.flatMap(\.activeSessions))
            return ("Inicio", ActivityBadge.statusLine(activity), HiveCommands.Shortcut.home.description)
        case .project(let id):
            let items = store.visibleProjects
            guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
            let item = items[index]
            return (item.project.name, ActivityBadge.statusLine(store.activity(of: item.project), isActive: item.isActive),
                    HiveCommands.Shortcut.project(index)?.description)
        }
    }
}
