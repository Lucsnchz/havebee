import Foundation

/// El mouse de los tests. AppKit sigue uno solo para todo el proceso: si dos tests que corren a la vez
/// aprietan el botón, los clics de uno se pierden. Cada test que simula clics lo toma y lo devuelve al terminar.
@MainActor
enum SharedMouse {
    private static var taken = false
    private static var waiting: [CheckedContinuation<Void, Never>] = []

    static func take() async {
        if taken { await withCheckedContinuation { waiting.append($0) } }
        taken = true
    }

    static func release() {
        // Pasa directo al que sigue: nadie se cuela en el medio.
        if waiting.isEmpty { taken = false } else { waiting.removeFirst().resume() }
    }
}
