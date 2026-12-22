import Foundation
import Testing
@testable import HiveCore

@Suite("La señal de estado que Codex manda por la terminal")
struct AgentSignalTests {
    func codex(_ state: AgentSignal.State, need: AgentSignal.Need? = nil, message: String? = nil, status: SessionStatus = .working,
               after previous: AgentSignal.State? = nil) -> AgentEventOutcome {
        AgentEventInterpreter.interpret(AgentSignal(app: "codex", state: state, need: need, message: message),
                                        agent: .codex, status: status, after: previous)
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

    @Test("Sigue trabajando: el permiso ya se resolvió, aunque la última tecla haya sido Esc")
    func working() {
        let approved = codex(.working, status: .attention, after: .blocked)
        #expect(approved.status == .working && approved.permissionSettled && approved.notification == nil)
        #expect(codex(.working, status: .idle).status == .working)
        #expect(codex(.working, status: .waiting).status == .working)
    }

    @Test("Listo: solo saca de «Necesita permiso»; el turno terminado lo cuenta notify, con la respuesta")
    func done() {
        for status in [SessionStatus.idle, .working, .waiting, .failed] {
            #expect(codex(.done, status: status, after: .working) == AgentEventOutcome(), "\(status)")
        }
        #expect(codex(.done, status: .attention, after: .blocked).status == .working)
    }

    @Test("Quieto con un turno en curso: lo frenaste, te toca. Después de uno que terminó o falló, solo dice que ya lo viste")
    func idle() {
        for (status, previous) in [(SessionStatus.working, AgentSignal.State.working), (.attention, .blocked)] {
            let stopped = codex(.idle, status: status, after: previous)
            #expect(stopped.status == .waiting && stopped.notification == nil)
        }
        for previous in [nil, .idle, .done, .error] as [AgentSignal.State?] {
            for status in [SessionStatus.idle, .working, .waiting, .failed] {
                #expect(codex(.idle, status: status, after: previous) == AgentEventOutcome(), "\(status)")
            }
        }
    }

    @Test("Un error es «Se cortó», con qué hacer")
    func failed() {
        for status in [SessionStatus.working, .attention, .waiting] {
            let outcome = codex(.error, status: status)
            #expect(outcome.status == .failed)
            #expect(outcome.notification == "Un error frenó el turno: fijate qué dice la terminal y reintentá")
        }
        #expect(codex(.error, message: "stream\ndisconnected").notification == "Un error frenó el turno: stream disconnected")
    }

    @Test("Lo que pregunta al arrancar: «Necesita permiso» y, al contestarlo, «Lista» (todavía no hubo ningún turno)")
    func startup() {
        func startup(_ state: AgentSignal.State, status: SessionStatus) -> AgentEventOutcome {
            AgentEventInterpreter.interpret(AgentSignal(app: "codex", state: state, need: .question, isStartup: true),
                                            agent: .codex, status: status, after: .blocked)
        }
        let asked = startup(.blocked, status: .idle)
        #expect(asked.status == .attention && asked.notification == "Te pregunta algo antes de empezar")
        let answered = startup(.idle, status: .attention)
        #expect(answered.status == .idle && answered.permissionSettled && answered.notification == nil)
        #expect(startup(.idle, status: .working) == AgentEventOutcome())
    }

    @Test("Solo vale la de Codex en una sesión de Codex: a los demás los siguen sus hooks")
    func onlyCodex() {
        for state in AgentSignal.State.allCases {
            for agent in SessionKind.allCases where agent != .codex {
                for app in ["codex", "claude-code", agent.rawValue] {
                    let signal = AgentSignal(app: app, state: state, need: .permission)
                    #expect(AgentEventInterpreter.interpret(signal, agent: agent, status: .working, after: nil) == AgentEventOutcome(), "\(agent) \(app)")
                }
            }
            // Un Claude lanzado desde Codex tampoco habla por la sesión.
            #expect(AgentEventInterpreter.interpret(AgentSignal(app: "claude-code", state: state), agent: .codex, status: .working, after: nil)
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

    @Test("El aviso de un turno que terminó espera mientras la señal diga otra cosa, y se cuenta cuando es el del último")
    func heldTurnEnd() {
        let start = Date.reference
        func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        #expect([.working, .blocked, .error].allSatisfy { HeldTurnEnd.waits(after: $0) })
        #expect(![nil, .idle, .done].contains { HeldTurnEnd.waits(after: $0) })

        var alone = HeldTurnEnd(AgentEventOutcome(status: .waiting), at: start)
        #expect(!alone.isOverdue(at: at(600)))
        let isLast = alone.heard(.done, at: at(0.5))
        #expect(isLast)

        // De un turno anterior: el del último puede estar por llegar.
        var queued = HeldTurnEnd(AgentEventOutcome(status: .waiting), at: start)
        let isOlder = !queued.heard(.done, at: at(60))
        #expect(isOlder && !queued.isOverdue(at: at(62)) && queued.isOverdue(at: at(63)))
        // Que ya lo viste no cambia nada; si siguió, no terminó.
        _ = queued.heard(.idle, at: at(61))
        #expect(queued.isOverdue(at: at(63)))
        _ = queued.heard(.working, at: at(62))
        #expect(!queued.isOverdue(at: at(600)))
    }

    @Test("Si la señal dice que trabaja y no se mueve nada por medio minuto, el aviso vale; con salida, permiso o la Mac dormida, no")
    func heldTurnGoesQuiet() {
        let start = Date.reference
        func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        /// En qué segundo se deja de esperar.
        func ends(signal: AgentSignal.State = .working, lastOutput: (Int) -> TimeInterval) -> Int? {
            var held = HeldTurnEnd(AgentEventOutcome(status: .waiting), at: start)
            return (1...600).first { held.tick(at: at(TimeInterval($0)), signal: signal, lastOutput: at(lastOutput($0))) }
        }
        #expect(ends { _ in -5 } == 30)
        #expect(ends { TimeInterval(min($0, 100)) } == 130)
        #expect(ends { TimeInterval($0 / 10 * 10) } == nil)
        for signal in [AgentSignal.State.blocked, .error, .idle] { #expect(ends(signal: signal) { _ in -5 } == nil) }

        // Durmió una hora: es un segundo más.
        var asleep = HeldTurnEnd(AgentEventOutcome(status: .waiting), at: start)
        let ended = (1...3).contains { asleep.tick(at: at(TimeInterval($0) * 3600), signal: .working, lastOutput: start) }
        #expect(!ended)
    }
}
