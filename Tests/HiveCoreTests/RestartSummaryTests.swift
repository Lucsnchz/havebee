import Foundation
import Testing
@testable import HiveCore

@Suite("Reiniciar para actualizar")
struct RestartSummaryTests {
    @Test("Dice primero lo que no vuelve y después lo que se retoma")
    func lines() {
        let summary = RestartSummary(resuming: ["Stock", "Codex 1"], cut: ["Claude 3"], lost: ["npm", "Servidor"])
        #expect(summary.lines.map(\.text) == [
            "Se cortan y no vuelven solos: «npm» y «Servidor».",
            "Se corta a mitad de lo que hacía: «Claude 3».",
            "Se cortan y se retoman al abrirlas: «Stock» y «Codex 1».",
        ])
        #expect(summary.lines.map(\.kind) == [.stops, .stops, .resumes])
        #expect(RestartSummary().isEmpty && RestartSummary().lines.isEmpty)
        let busy = RestartSummary(operations: ["una operación de git", "el clon de «panel»"])
        #expect(!busy.isEmpty)
        let unsent = RestartSummary(resuming: ["Stock"], unsent: ["Claude 3"])
        #expect(unsent.lines.map(\.text) == ["Se corta y se retoma al abrirla: «Stock».", "Se pierde lo que escribiste sin enviar en «Claude 3»."])
        #expect(RestartSummary(unsent: ["Claude 3"]).isEmpty, "no hay nada trabajando")
        #expect(busy.lines == [.init(kind: .stops, text: "Queda a medias: una operación de git y el clon de «panel».")])
    }

    @Test("Una lista larga se acorta")
    func longList() {
        #expect(RestartSummary.list(["a"]) == "«a».")
        #expect(RestartSummary.list(["a", "b", "c"]) == "«a», «b» y «c».")
        #expect(RestartSummary.list(["a", "b", "c", "d", "e"]) == "«a», «b», «c» y 2 más.")
    }

    @Test("La calma es un rato seguido: si algo arranca o tocás algo, se vuelve a contar")
    func calm() {
        var watch = CalmWatch()
        let start = Date(timeIntervalSince1970: 0)
        func at(_ seconds: TimeInterval, for needed: TimeInterval = 10, busy: Bool = false, touch: TimeInterval? = nil) -> Bool {
            watch.isCalm(for: needed, busy: busy, lastTouch: touch.map(start.addingTimeInterval), now: start.addingTimeInterval(seconds))
        }
        #expect(!at(0, busy: true))
        #expect(!at(1))
        #expect(!at(9))
        #expect(!at(10, busy: true))
        #expect(!at(11))
        #expect(!at(20))
        #expect(!at(22, touch: 15))
        #expect(at(25, touch: 15))
        #expect(!at(25, for: 120, touch: 15))
        #expect(at(135, for: 120, touch: 15))
    }
}
