import Foundation
import Testing
@testable import HiveCore

@Suite("Las cuentas de la tira de pestañas")
struct TabStripTests {
    @Test("Si entran, cada una usa su ancho; si no, ceden las largas y las cortas quedan enteras")
    func widths() {
        #expect(TabStrip.widths(natural: [100, 300, 200], available: 700) == [100, 300, 200])
        #expect(TabStrip.widths(natural: [100, 600, 500], available: 708) == [100, 300, 300])
        // Con muchas, no bajan de un ancho legible: la tira se desplaza.
        #expect(TabStrip.widths(natural: [500, 500, 90, 500], available: 400) == [220, 220, 90, 220])
        #expect(TabStrip.widths(natural: [], available: 400).isEmpty)
    }

    @Test("Una al lado de la otra, con su separación")
    func layout() {
        let layout = TabStrip.layout([100, 50, 200])
        #expect(layout.origins == [0, 104, 158] && layout.width == 358)
        #expect(TabStrip.layout([]).width == 0)
    }

    @Test("Cae en el lugar más cercano: cambia al pasar la mitad de la vecina", arguments: [
        (0, 0), (51, 0), (53, 1), (104, 1), (205, 1), (207, 2), (308, 2), (999, 2), (-50, 0),
    ])
    func target(x: CGFloat, index: Int) {
        // Arrastrando una de 80 entre una de 100 y otra de 200: sus lugares empiezan en 0, 104 y 308.
        #expect(TabStrip.target(x: x, width: 80, others: [100, 200]) == index)
    }

    @Test("Cerca de un borde avanza, más rápido cuanto más te acercás; en el medio no")
    func edges() {
        #expect(TabStrip.edgeStep(pointer: 300, visible: 600) == 0)
        #expect(TabStrip.edgeStep(pointer: 41, visible: 600) == 0 && TabStrip.edgeStep(pointer: 559, visible: 600) == 0)
        let near = TabStrip.edgeStep(pointer: 570, visible: 600), at = TabStrip.edgeStep(pointer: 599, visible: 600)
        #expect(near > 0 && at > near)
        #expect(TabStrip.edgeStep(pointer: 30, visible: 600) == -near)
        // Muy pasado del borde no se acelera sin límite, y una tira sin ancho no se mueve.
        #expect(TabStrip.edgeStep(pointer: 5000, visible: 600) == TabStrip.edgeStep(pointer: 700, visible: 600))
        #expect(TabStrip.edgeStep(pointer: 0, visible: 0) == 0)
    }

    @Test("La rueda: un paso lento mueve igual, uno muy rápido no se pasa y una rueda suave va tal cual")
    func wheel() {
        #expect(TabStrip.wheelDelta(-0.1, precise: false, visible: 600) == 40)
        #expect(TabStrip.wheelDelta(-1, precise: false, visible: 600) == 40 && TabStrip.wheelDelta(2, precise: false, visible: 600) == -80)
        #expect(TabStrip.wheelDelta(-50, precise: false, visible: 600) == 480)
        #expect(TabStrip.wheelDelta(-3.5, precise: true, visible: 600) == 3.5)
    }
}
