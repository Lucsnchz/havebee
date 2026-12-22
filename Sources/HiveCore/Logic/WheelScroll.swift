import Foundation

/// Cuántos renglones avanza la terminal con cada paso de la rueda de un mouse.
public enum WheelScroll {
    /// Primero sube a un paso entero y después multiplica: macOS informa 0,1 en un paso lento, y
    /// multiplicado por la velocidad seguiría redondeando a cero. El signo es el de `delta`.
    public static func lines(delta: Double, speed: Int) -> Int {
        guard delta != 0 else { return 0 }
        let steps = max(1, Int(abs(delta).rounded()))
        return (delta > 0 ? steps : -steps) * max(1, speed)
    }
}
