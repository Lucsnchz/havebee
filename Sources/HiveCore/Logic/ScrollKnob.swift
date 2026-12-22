import Foundation

/// Dónde va el tirador de una barra de desplazamiento vertical. Las medidas van desde arriba.
public struct ScrollKnob: Equatable, Sendable {
    public let track: Double
    public let top: Double
    public let length: Double

    /// `visible`: qué parte del contenido se ve (0 a 1). `position`: 0 arriba de todo, 1 al final.
    /// `minimum`: con miles de renglones, la proporción real daría algo demasiado chico para agarrar.
    public init(track: Double, visible: Double, position: Double, minimum: Double) {
        self.track = max(track, 0)
        length = min(max(self.track * visible, minimum), self.track)
        top = (self.track - length) * min(max(position, 0), 1)
    }

    /// Si un punto cae sobre el tirador.
    public func contains(_ y: Double) -> Bool { y >= top && y <= top + length }

    /// La posición (0 a 1) que corresponde a llevar el tirador hasta `top`.
    public func position(at top: Double) -> Double {
        let room = track - length
        return room > 0 ? min(max(top / room, 0), 1) : 1
    }
}
