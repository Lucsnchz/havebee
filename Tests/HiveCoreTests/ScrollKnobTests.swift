import Testing
@testable import HiveCore

@Suite("Tirador de la barra de desplazamiento")
struct ScrollKnobTests {
    @Test("El tamaño es la parte que se ve, y la posición lo lleva de punta a punta")
    func geometry() {
        let top = ScrollKnob(track: 400, visible: 0.25, position: 0, minimum: 40)
        #expect(top.length == 100 && top.top == 0)
        let end = ScrollKnob(track: 400, visible: 0.25, position: 1, minimum: 40)
        #expect(end.top == 300)
        #expect(end.contains(350) && !end.contains(299))
        // Un valor fuera de rango no lo saca de la barra.
        #expect(ScrollKnob(track: 400, visible: 0.25, position: 3, minimum: 40).top == 300)
    }

    @Test("Con miles de renglones se puede agarrar, y en una terminal bajita no se pasa del alto")
    func minimum() {
        #expect(ScrollKnob(track: 400, visible: 0.002, position: 0.5, minimum: 40).length == 40)
        let short = ScrollKnob(track: 30, visible: 0.1, position: 0.5, minimum: 40)
        #expect(short.length == 30 && short.top == 0)
        #expect(short.position(at: 10) == 1)
    }

    @Test("Llevarlo a un lugar y dibujarlo ahí dan lo mismo", arguments: [0, 0.2, 0.5, 1])
    func roundTrip(position: Double) {
        let knob = ScrollKnob(track: 500, visible: 0.01, position: position, minimum: 40)
        #expect(abs(knob.position(at: knob.top) - position) < 0.0001)
        #expect(knob.position(at: -50) == 0 && knob.position(at: 900) == 1)
    }
}
