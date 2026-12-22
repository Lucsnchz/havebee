import Foundation

/// Qué partes de algo que se desplaza ya estuvieron a la vista. Saltar al final arrastrando la barra no
/// cuenta como haberlo visto entero: lo del medio nunca apareció.
public struct SeenRanges: Equatable, Sendable {
    private var ranges: [ClosedRange<Double>] = []
    private var height: Double = 0
    /// Queda así aunque después cambie el ancho: ya lo leíste.
    public private(set) var isComplete = false

    public init() {}

    /// `range` está a la vista, de algo que mide `height`. Con otro alto el texto se acomodó distinto, así que
    /// lo que faltaba se mira de nuevo.
    public mutating func show(_ range: ClosedRange<Double>, of height: Double) {
        guard !isComplete, height > 0 else { return }
        if abs(height - self.height) > 0.5 {
            ranges = []
            self.height = height
        }
        var merged: [ClosedRange<Double>] = []
        for next in (ranges + [range]).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, next.lowerBound <= last.upperBound + 0.5 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, next.upperBound)
            } else {
                merged.append(next)
            }
        }
        ranges = merged
        isComplete = merged.contains { $0.lowerBound <= 1 && $0.upperBound >= height - 1 }
    }
}
