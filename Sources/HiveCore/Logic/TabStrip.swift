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

    /// Dónde empieza cada pestaña y cuánto mide la tira entera.
    public static func layout(_ widths: [CGFloat]) -> (origins: [CGFloat], width: CGFloat) {
        var x: CGFloat = 0
        let origins = widths.map { width in
            defer { x += width + spacing }
            return x
        }
        return (origins, max(0, x - spacing))
    }

    /// El lugar que le toca a una pestaña que se arrastra: de todos los que podría ocupar entre las
    /// demás, el que empieza más cerca de su borde izquierdo (`x`).
    public static func target(x: CGFloat, width: CGFloat, others: [CGFloat]) -> Int {
        let distances = (0...others.count).map { index in
            var widths = others
            widths.insert(width, at: index)
            return abs(layout(widths).origins[index] - x)
        }
        return distances.indices.min { distances[$0] < distances[$1] } ?? 0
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
