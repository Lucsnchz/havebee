import CoreGraphics
import Foundation

/// Las cuentas de la tira de pestañas de la vista compacta: cuánto mide cada una, dónde empieza y en qué
/// lugar cae la que estás arrastrando.
public enum TabStrip {
    public static let spacing: CGFloat = 4
    /// Con menos que esto un título largo ya no dice nada: es mejor desplazar la tira.
    static let longTitleWidth: CGFloat = 220

    /// Cada título usa su ancho natural. Si no entran todos, reparte el espacio libre entre los
    /// largos; los cortos dejan lugar a los demás. Con muchas pestañas conserva un ancho legible
    /// y deja desplazarse, en vez de achicarlas hasta convertirlas en íconos.
    public static func widths(natural: [CGFloat], available: CGFloat) -> [CGFloat] {
        var widths = natural
        var remaining = max(0, available - spacing * CGFloat(max(0, natural.count - 1)))
        var count = natural.count
        // Primero reserva lo que necesitan los títulos cortos; el resto comparte lo que queda.
        for index in natural.indices.sorted(by: { natural[$0] < natural[$1] }) {
            let width = min(natural[index], max(longTitleWidth, remaining / CGFloat(count)))
            widths[index] = width
            remaining -= width
            count -= 1
        }
        return widths
    }

    /// Una pestaña de la tira y la rama de su sesión.
    public struct Tab: Equatable, Sendable {
        public let id: UUID
        public let branch: UUID

        public init(id: UUID, branch: UUID) {
            self.id = id
            self.branch = branch
        }
    }

    /// Un tramo de pestañas seguidas de la misma rama: lleva el nombre de la rama una sola vez, adelante.
    public struct Run: Identifiable, Equatable, Sendable {
        /// La rama y qué número de tramo suyo es: así la etiqueta se desliza cuando cambia el orden.
        public struct ID: Hashable, Sendable {
            public let branch: UUID
            let index: Int
        }

        public let id: ID
        /// Su primera pestaña.
        public let first: UUID
    }

    public static func runs(_ tabs: [Tab]) -> [Run] {
        var seen: [UUID: Int] = [:]
        return starts(tabs).map { index in
            let tab = tabs[index]
            defer { seen[tab.branch, default: 0] += 1 }
            return Run(id: Run.ID(branch: tab.branch, index: seen[tab.branch] ?? 0), first: tab.id)
        }
    }

    /// Los lugares donde empieza un tramo.
    private static func starts(_ tabs: [Tab]) -> [Int] {
        tabs.indices.filter { $0 == 0 || tabs[$0].branch != tabs[$0 - 1].branch }
    }

    /// Lo que ocupan las etiquetas de rama. `labels`: cuánto mide la de cada rama; vacío si no se muestran.
    public static func labelSpace(_ tabs: [Tab], labels: [UUID: CGFloat]) -> CGFloat {
        starts(tabs).compactMap { labels[tabs[$0].branch] }.reduce(0) { $0 + $1 + spacing }
    }

    public struct Placement: Equatable, Sendable {
        /// Dónde empieza cada pestaña.
        public var tabs: [CGFloat] = []
        /// Dónde empieza la etiqueta que va delante de una pestaña, si empieza un tramo.
        public var labels: [UUID: CGFloat] = [:]
        /// Cuánto mide la tira entera.
        public var width: CGFloat = 0
    }

    /// Una al lado de la otra, cada tramo con su etiqueta adelante.
    public static func place(_ tabs: [Tab], widths: [CGFloat], labels: [UUID: CGFloat]) -> Placement {
        var placement = Placement()
        var x: CGFloat = 0
        let starts = Set(starts(tabs))
        for (index, (tab, width)) in zip(tabs, widths).enumerated() {
            if starts.contains(index), let label = labels[tab.branch] {
                placement.labels[tab.id] = x
                x += label + spacing
            }
            placement.tabs.append(x)
            x += width + spacing
        }
        placement.width = max(0, x - spacing)
        return placement
    }

    /// El lugar que le toca a una pestaña que se arrastra: de todos los que podría ocupar entre las
    /// demás, el que empieza más cerca de su borde izquierdo (`x`).
    public static func target(x: CGFloat, of tab: Tab, width: CGFloat, others: [Tab], widths: [CGFloat],
                              labels: [UUID: CGFloat]) -> Int {
        let distances = (0...others.count).map { index in
            var tabs = others, all = widths
            tabs.insert(tab, at: index)
            all.insert(width, at: index)
            return abs(place(tabs, widths: all, labels: labels).tabs[index] - x)
        }
        return distances.indices.min { distances[$0] < distances[$1] } ?? 0
    }

    /// El borde difuminado del lado donde hay más pestañas.
    public static let fade: CGFloat = 24

    /// Las pestañas que no se ven, o que quedaron cortadas antes de su estado (va al final de cada una).
    /// `visible`: lo que se ve de la tira.
    public static func hidden(_ frames: [UUID: CGRect], visible: ClosedRange<CGFloat>) -> Set<UUID> {
        Set(frames.filter { _, frame in
            let status = frame.maxX - 16
            return status < visible.lowerBound + fade / 2 || status > visible.upperBound - fade / 2
        }.keys)
    }

    /// Cuánto hay que correr la tira para que una pestaña (`frame`) quede entera a la vista, fuera del
    /// difuminado. Cero si ya se ve. De una más ancha que la tira se ve el comienzo.
    public static func reveal(_ frame: CGRect, visible: ClosedRange<CGFloat>) -> CGFloat {
        let margin = fade + spacing
        let before = frame.minX - margin - visible.lowerBound
        let after = frame.maxX + margin - visible.upperBound
        return before < 0 ? before : max(0, min(before, after))
    }

    /// Cuánto avanza la tira en cada paso mientras arrastrás cerca de uno de sus bordes: más rápido cuanto
    /// más te acercás (o si te pasás). Cero lejos de los bordes. `pointer` es desde el borde izquierdo de lo
    /// que se ve.
    public static func edgeStep(pointer: CGFloat, visible: CGFloat) -> CGFloat {
        let zone = min(40, visible / 4)
        guard zone > 0 else { return 0 }
        func speed(_ depth: CGFloat) -> CGFloat { depth <= 0 ? 0 : 3 + min(depth / zone, 1.5) * 9 }
        return speed(pointer - (visible - zone)) - speed(zone - pointer)
    }

    /// Cuánto corre la tira un paso de la rueda del mouse. macOS manda 0,1 en un paso lento: cada paso mueve al
    /// menos `wheelStep` puntos, y uno muy rápido no se saltea pestañas. Una rueda suave (`precise`) ya manda
    /// puntos, de a poco.
    public static func wheelDelta(_ delta: CGFloat, precise: Bool, visible: CGFloat) -> CGFloat {
        guard !precise, delta != 0 else { return -delta }
        let step = min(max(abs(delta), 1) * wheelStep, max(wheelStep, visible * 0.8))
        return delta < 0 ? step : -step
    }

    static let wheelStep: CGFloat = 40
}
