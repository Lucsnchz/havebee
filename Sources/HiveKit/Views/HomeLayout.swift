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
    }

    func makeCache(subviews: Subviews) -> Arrangement { Arrangement() }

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
        var frames: [CGRect] = []
        var top: CGFloat = 0
        for (index, row) in rows.enumerated() {
            if index > 0 { top += Self.rowSpacing }
            var x: CGFloat = 0
            var bottom = top
            for block in row {
                frames.append(CGRect(x: x, y: top, width: span(block.span), height: Self.titleHeight))
                let first = frames.count
                var y = top + Self.titleHeight + Self.titleSpacing
                for line in Self.lines(block) {
                    let heights = line.map { item in
                        subviews[first + item.card].sizeThatFits(ProposedViewSize(width: span(item.span), height: nil)).height
                    }
                    // Las de un renglón, del alto de la más alta, sin contar la desplegada.
                    let common = zip(line, heights).filter { $0.0.card != block.expanded }.map(\.1).max() ?? 0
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
        cache = Arrangement(width: width, frames: frames, height: top)
    }
}
