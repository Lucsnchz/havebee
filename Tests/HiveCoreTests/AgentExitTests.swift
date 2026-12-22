import Foundation
import Testing
@testable import HiveCore

@Suite("Un agente que se cierra solo")
struct AgentExitTests {
    @Test("Cuenta si trabajaba, estaba en pausa o te esperaba; no si terminó bien, si se lo pediste o si no hacía nada")
    func rule() {
        let busy: [SessionStatus] = [.working, .paused, .waiting, .attention, .failed]
        for status in busy {
            #expect(AgentExit.closedByItself(status: status, code: 1, requested: false), "\(status)")
            // Lo mató una señal: no hay código.
            #expect(AgentExit.closedByItself(status: status, code: nil, requested: false), "\(status)")
            #expect(!AgentExit.closedByItself(status: status, code: 0, requested: false), "\(status)")
            #expect(!AgentExit.closedByItself(status: status, code: 1, requested: true), "\(status)")
        }
        for status in [SessionStatus.idle, .dormant, .exited(1), .exited(nil)] {
            #expect(!AgentExit.closedByItself(status: status, code: 1, requested: false), "\(status)")
        }
        // La que se lanzó de fondo y todavía no viste también te espera.
        #expect(AgentExit.closedByItself(status: .idle, code: 1, requested: false, unseen: true))
        #expect(!AgentExit.closedByItself(status: .idle, code: 0, requested: false, unseen: true))
        #expect(!AgentExit.closedByItself(status: .exited(1), code: 1, requested: false, unseen: true))
    }

    @Test("El texto dice si quedó a mitad de algo y con qué código")
    func text() {
        #expect(AgentExit.text(agent: .claude, status: .working, code: 137)
            == "Claude dejó de correr a mitad de la tarea (código 137): reabrila para seguir.")
        #expect(AgentExit.text(agent: .codex, status: .waiting, code: nil) == "Codex dejó de correr: reabrila para seguir.")
    }

    /// Lo que se manda a la terminal, de a una cosa por vez.
    private func request(_ inputs: [String], at now: Date = .reference) -> AgentCloseRequest {
        var request = AgentCloseRequest()
        for input in inputs { request.typed(Array(input.utf8)[...], at: now) }
        return request
    }

    @Test("Ctrl+C, Ctrl+D y los comandos para salir explican el cierre", arguments: [
        ["\u{3}"], ["\u{4}"], ["\u{1B}[99;5u"], ["\u{1B}[100;5u"], ["/exit\r"], ["/", "e", "x", "i", "t", "\r"], ["/ex", "\r"],
        ["/quit", "\u{1B}[13u"], ["exit\r"], [" :q ", "\r"], ["/exot", "\u{7F}", "\u{7F}", "it", "\r"], ["hola\r", "/exit\r"],
    ])
    func closing(inputs: [String]) {
        let request = request(inputs)
        #expect(request.explainsExit(at: .reference.addingTimeInterval(5)))
        // Mucho después ya es otra cosa.
        #expect(!request.explainsExit(at: .reference.addingTimeInterval(60)))
    }

    @Test("Un pedido común no, tampoco después de haber querido salir", arguments: [
        [], ["\r"], ["arreglá el /exit\r"], ["/ef", "\r"], ["/exit"], ["\u{1B}"], ["\u{1B}[A", "\r"], ["\u{3}", "seguí\r"], ["/exit\r", "hola\r"],
        ["\u{1B}[99u"], ["c"],
    ])
    func notClosing(inputs: [String]) {
        #expect(!request(inputs).explainsExit(at: .reference))
    }
}
