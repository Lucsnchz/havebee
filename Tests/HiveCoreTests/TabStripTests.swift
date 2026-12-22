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

    /// Una pestaña por letra: las mayúsculas son de una rama y las minúsculas de otra.
    private static let main = UUID(), other = UUID()
    private static let ids = Dictionary(uniqueKeysWithValues: "ABCDxyz".map { ($0, UUID()) })
    private static func tabs(_ names: String) -> [TabStrip.Tab] {
        names.map { TabStrip.Tab(id: ids[$0]!, branch: $0.isUppercase ? main : other) }
    }

    @Test("Una al lado de la otra, con su separación")
    func place() {
        let placement = TabStrip.place(Self.tabs("ABC"), widths: [100, 50, 200], labels: [:])
        #expect(placement.tabs == [0, 104, 158] && placement.labels.isEmpty && placement.width == 358)
        #expect(TabStrip.place([], widths: [], labels: [:]).width == 0)
    }

    @Test("La rama va una vez por tramo, delante de su primera pestaña")
    func runs() {
        let tabs = Self.tabs("ABxyC")
        let runs = TabStrip.runs(tabs)
        #expect(runs.map(\.first) == ["A", "x", "C"].map { Self.ids[$0]! } && runs.map(\.id.branch) == [Self.main, Self.other, Self.main])
        #expect(Set(runs.map(\.id)).count == 3)
        let labels: [UUID: CGFloat] = [Self.main: 30, Self.other: 50]
        let placement = TabStrip.place(tabs, widths: [100, 100, 100, 100, 100], labels: labels)
        #expect(placement.tabs == [34, 138, 296, 400, 538] && placement.width == 638)
        #expect(placement.labels == [Self.ids["A"]!: 0, Self.ids["x"]!: 242, Self.ids["C"]!: 504])
        #expect(TabStrip.labelSpace(tabs, labels: labels) == 122 && TabStrip.labelSpace(tabs, labels: [:]) == 0)
    }

    @Test("Cae en el lugar más cercano: cambia al pasar la mitad de la vecina", arguments: [
        (0, 0), (51, 0), (53, 1), (104, 1), (205, 1), (207, 2), (308, 2), (999, 2), (-50, 0),
    ])
    func target(x: CGFloat, index: Int) {
        // Arrastrando una de 80 entre una de 100 y otra de 200: sus lugares empiezan en 0, 104 y 308.
        #expect(TabStrip.target(x: x, of: Self.tabs("C")[0], width: 80, others: Self.tabs("AB"), widths: [100, 200], labels: [:]) == index)
    }

    @Test("Con etiquetas cuenta la que aparecería: los lugares siguen de izquierda a derecha, sin ir y venir")
    func targetWithLabels() {
        let labels: [UUID: CGFloat] = [Self.main: 60, Self.other: 90]
        let others = Self.tabs("AxByCz")
        let targets = stride(from: CGFloat(-20), through: 1400, by: 1).map {
            TabStrip.target(x: $0, of: Self.tabs("D")[0], width: 120, others: others, widths: [100, 80, 200, 90, 100, 96], labels: labels)
        }
        #expect(targets == targets.sorted() && Set(targets) == Set(0...6))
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

    @Test("Elegir una pestaña corre la tira lo justo para que se vea entera, sin quedar bajo el difuminado")
    func reveal() {
        func delta(_ x: CGFloat, _ width: CGFloat) -> CGFloat {
            TabStrip.reveal(CGRect(x: x, y: 0, width: width, height: 30), visible: 1000...1600)
        }
        #expect(delta(1100, 200) == 0 && delta(1028, 200) == 0)
        #expect(delta(1010, 200) == -18 && delta(300, 200) == -728) // a la izquierda
        #expect(delta(1500, 200) == 128 && delta(2000, 200) == 628) // a la derecha
        #expect(delta(1500, 900) == 472) // más ancha que la tira: desde el comienzo
    }

    @Test("Escondida: la que no deja ver su estado, que va al final")
    func hidden() {
        let ids = (0..<4).map { _ in UUID() }
        let frames = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, CGRect(x: CGFloat($0) * 200, y: 0, width: 196, height: 30)) })
        #expect(TabStrip.hidden(frames, visible: -6...394) == [ids[2], ids[3]])
        #expect(TabStrip.hidden(frames, visible: 150...594) == [ids[3]]) // de la primera se ve el estado
        #expect(TabStrip.hidden(frames, visible: 180...594) == [ids[0], ids[3]])
    }

    @Test("La rueda: un paso lento mueve igual, uno muy rápido no se pasa y una rueda suave va tal cual")
    func wheel() {
        #expect(TabStrip.wheelDelta(-0.1, precise: false, visible: 600) == 40)
        #expect(TabStrip.wheelDelta(-1, precise: false, visible: 600) == 40 && TabStrip.wheelDelta(2, precise: false, visible: 600) == -80)
        #expect(TabStrip.wheelDelta(-50, precise: false, visible: 600) == 480)
        #expect(TabStrip.wheelDelta(-3.5, precise: true, visible: 600) == 3.5)
    }
}
