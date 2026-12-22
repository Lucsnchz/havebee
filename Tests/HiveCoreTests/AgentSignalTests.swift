import Foundation
import Testing
@testable import HiveCore

@Suite("La señal de estado que Codex manda por la terminal")
struct AgentSignalTests {
    func codex(_ state: AgentSignal.State, need: AgentSignal.Need? = nil, message: String? = nil, status: SessionStatus = .working,
               interrupted: Bool = false) -> AgentEventOutcome {
        AgentEventInterpreter.interpret(AgentSignal(app: "codex", state: state, need: need, message: message),
                                        agent: .codex, status: status, interrupted: interrupted)
    }

    @Test("Frenado: «Necesita permiso», con lo que pide", arguments: [
        (.permission, nil, "Necesita tu permiso para seguir."),
        (.permission, "touch a.txt", "Pide permiso: touch a.txt"),
        (.question, nil, "Te hace una pregunta"),
        (.question, "¿Uso Pest?", "Te hace una pregunta: ¿Uso Pest?"),
        (.auth, nil, "Necesita que inicies sesión"),
        (nil, nil, "Necesita que le respondas para seguir"),
    ] as [(AgentSignal.Need?, String?, String)])
    func blocked(need: AgentSignal.Need?, message: String?, text: String) {
        for status in [SessionStatus.working, .idle, .waiting, .failed] {
            let outcome = codex(.blocked, need: need, message: message, status: status)
            #expect(outcome.status == .attention && outcome.notification == text, "\(status)")
        }
    }

    @Test("Sigue trabajando: el permiso ya se resolvió; si la cortaste, un aviso atrasado no la reanima")
    func working() {
        let approved = codex(.working, status: .attention)
        #expect(approved.status == .working && approved.permissionSettled && approved.notification == nil)
        #expect(codex(.working, status: .idle).status == .working)
        #expect(codex(.working, status: .waiting, interrupted: true) == AgentEventOutcome())
    }

    @Test("Listo o quieto: solo saca de «Necesita permiso»; el turno terminado lo cuenta notify, con la respuesta")
    func doneAndIdle() {
        for status in [SessionStatus.idle, .working, .waiting, .failed] {
            #expect(codex(.done, status: status) == AgentEventOutcome(), "\(status)")
            #expect(codex(.idle, status: status) == AgentEventOutcome(), "\(status)")
        }
        #expect(codex(.done, status: .attention).status == .working)
        let rejected = codex(.idle, status: .attention)
        #expect(rejected.status == .waiting && rejected.notification == nil)
    }

    @Test("Un error es «Se cortó», con qué hacer; si la cortaste vos, no hay nada que avisar")
    func failed() {
        for status in [SessionStatus.working, .attention, .waiting] {
            let outcome = codex(.error, status: status)
            #expect(outcome.status == .failed)
            #expect(outcome.notification == "Un error frenó el turno: fijate qué dice la terminal y reintentá")
        }
        #expect(codex(.error, message: "stream\ndisconnected").notification == "Un error frenó el turno: stream disconnected")
        #expect(codex(.error, status: .waiting, interrupted: true) == AgentEventOutcome())
    }

    @Test("Solo vale la de Codex en una sesión de Codex: a los demás los siguen sus hooks")
    func onlyCodex() {
        for state in AgentSignal.State.allCases {
            for agent in SessionKind.allCases where agent != .codex {
                for app in ["codex", "claude-code", agent.rawValue] {
                    let signal = AgentSignal(app: app, state: state, need: .permission)
                    #expect(AgentEventInterpreter.interpret(signal, agent: agent, status: .working) == AgentEventOutcome(), "\(agent) \(app)")
                }
            }
            // Un Claude lanzado desde Codex tampoco habla por la sesión.
            #expect(AgentEventInterpreter.interpret(AgentSignal(app: "claude-code", state: state), agent: .codex, status: .working)
                == AgentEventOutcome())
        }
    }

    @Test("El mensaje se muestra limpio: sin caracteres invisibles ni de control, en una línea y corto")
    func cleanMessage() {
        #expect(AgentSignal(app: "codex", state: .blocked, message: "rm \u{202E}txt.a\u{200B}\u{7}\n b").message == "rm txt.a b")
        #expect(AgentSignal(app: "codex", state: .blocked, message: "\u{202E}\u{2066} ").message == nil)
        #expect(AgentSignal(app: "codex", state: .blocked, message: "Migración ñandú 🐝").message == "Migración ñandú 🐝")
        #expect(AgentSignal(app: "codex", state: .blocked, message: String(repeating: "a", count: 500)).message?.count == 121)
    }
}
