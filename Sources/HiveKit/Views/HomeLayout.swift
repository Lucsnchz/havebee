import SwiftUI

/// Ubica los títulos de los grupos y sus tarjetas. Es una sola disposición, y no filas dentro de filas, para
/// que una tarjeta siga siendo la misma vista cuando cambia de lugar: si no, cada vez que otra sesión cambia
/// de estado se perdería el teclado de la respuesta que estás escribiendo.
struct HomeLayout: Layout {
    /// Un grupo: su título y después sus tarjetas, en ese orden entre las vistas.
    struct Block: Equatable {
        let span: Int
        let cards: Int
        /// La tarjeta desplegada, que ocupa dos columnas si las hay.
        var expanded: Int?
    }

    let columns: Int
    /// Los grupos de cada fila.
    let rows: [[Block]]
    /// La sesión de la tarjeta desplegada: mientras escribís, lo que tiene arriba no cambia de alto.
    var expanded: UUID?

    static let titleHeight: CGFloat = 22
    static let titleSpacing: CGFloat = 12
    static let rowSpacing: CGFloat = 28
    private var spacing: CGFloat { HomeSessionGroups.spacing }

    /// Cómo se reparten las tarjetas de un grupo: en cada renglón, cuál va y cuántas columnas ocupa.
    static func lines(_ block: Block) -> [[(card: Int, span: Int)]] {
        var lines: [[(card: Int, span: Int)]] = []
        var free = 0
        for card in 0..<block.cards {
            let span = card == block.expanded ? min(2, block.span) : 1
            if span > free {
                lines.append([])
                free = block.span
            }
            lines[lines.count - 1].append((card, span))
            free -= span
        }
        return lines
    }

    struct Arrangement {
        var width: CGFloat = -1
        var frames: [CGRect] = []
        var height: CGFloat = 0
        var held: Held?
    }

    /// Cuánto medía cada renglón de arriba de la desplegada al desplegarla. Una sesión que pide permiso
    /// necesita dos renglones más: si creciera ahí, correría el campo.
    struct Held {
        let expanded: UUID
        let width: CGFloat
        let rows: [[Block]]
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Arrangement { Arrangement() }
    func updateCache(_ cache: inout Arrangement, subviews: Subviews) { cache = Arrangement(held: cache.held) }

    /// La fila de la desplegada, qué grupo es en ella y en qué renglón está.
    private var expandedPlace: (row: Int, block: Int, line: Int)? {
        for (row, blocks) in rows.enumerated() {
            for (index, block) in blocks.enumerated() {
                guard let card = block.expanded, let line = Self.lines(block).firstIndex(where: { $0.contains { $0.card == card } }) else { continue }
                return (row, index, line)
            }
        }
        return nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Arrangement) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: HomeSessionGroups.cardMinWidth, height: 0)).width
        arrange(width: width, subviews: subviews, cache: &cache)
        return CGSize(width: width, height: cache.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Arrangement) {
        arrange(width: bounds.width, subviews: subviews, cache: &cache)
        for (subview, frame) in zip(subviews, cache.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews, cache: inout Arrangement) {
        guard cache.width != width, width.isFinite else { return }
        let column = max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        func span(_ count: Int) -> CGFloat { column * CGFloat(count) + spacing * CGFloat(count - 1) }
        let place = expandedPlace
        var held = expanded.flatMap { id in place.map { Held(expanded: id, width: width, rows: Array(rows.prefix($0.row + 1))) } }
        // Si cambió el ancho o alguien de arriba se fue, se mide de nuevo.
        let known = cache.held.flatMap { $0.expanded == held?.expanded && $0.width == width && $0.rows == held?.rows ? $0.heights : nil }
        var frames: [CGRect] = []
        var top: CGFloat = 0
        for (index, row) in rows.enumerated() {
            if index > 0 { top += Self.rowSpacing }
            var x: CGFloat = 0
            var bottom = top
            for (blockIndex, block) in row.enumerated() {
                frames.append(CGRect(x: x, y: top, width: span(block.span), height: Self.titleHeight))
                let first = frames.count
                var y = top + Self.titleHeight + Self.titleSpacing
                for (lineIndex, line) in Self.lines(block).enumerated() {
                    let isAbove = place.map { index < $0.row || (index == $0.row && blockIndex == $0.block && lineIndex < $0.line) } ?? false
                    let height = isAbove ? known?[held?.heights.count ?? 0] : nil
                    let heights = height.map { Array(repeating: $0, count: line.count) } ?? line.map { item in
                        subviews[first + item.card].sizeThatFits(ProposedViewSize(width: span(item.span), height: nil)).height
                    }
                    // Las de un renglón, del alto de la más alta, sin contar la desplegada.
                    let common = zip(line, heights).filter { $0.0.card != block.expanded }.map(\.1).max() ?? 0
                    if isAbove { held?.heights.append(common) }
                    var cardX = x
                    for (item, height) in zip(line, heights) {
                        let expanded = item.card == block.expanded
                        frames.append(CGRect(x: cardX, y: y, width: span(item.span), height: expanded ? height : common))
                        cardX += span(item.span) + spacing
                    }
                    y += (heights.max() ?? 0) + spacing
                }
                bottom = max(bottom, y - spacing)
                x += span(block.span) + spacing
            }
            top = bottom
        }
        cache = Arrangement(width: width, frames: frames, height: top, held: held)
    }
}
