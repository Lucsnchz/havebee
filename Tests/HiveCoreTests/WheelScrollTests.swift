import Testing
@testable import HiveCore

@Suite("Rueda del mouse en la terminal")
struct WheelScrollTests {
    @Test("Un paso lento (0,1) avanza lo mismo que uno normal, y uno rápido más", arguments: [
        (0.1, 3, 3), (-0.1, 3, -3), (1, 3, 3), (-1, 3, -3), (2.4, 3, 6), (5, 3, 15),
        (0.1, 1, 1), (4, 1, 4), (0.1, 10, 10), (1, 0, 1), (0, 3, 0),
    ])
    func lines(delta: Double, speed: Int, expected: Int) {
        #expect(WheelScroll.lines(delta: delta, speed: speed) == expected)
    }
}
