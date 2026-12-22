import Foundation
import Testing
@testable import HiveCore

@Suite("Ayuda de una pestaña: qué pasa en la sesión")
struct SessionHintTests {
    private func session(_ kind: SessionKind = .claude, reply: String? = nil, pending: Bool = false, elsewhere: String? = nil) -> Session {
        Session(name: "Claude 1", kind: kind, createdAt: .distantPast, lastMessage: reply,
                pendingWork: pending ? PendingAgentWork(launchId: UUID(), since: .distantPast) : nil, elsewhere: elsewhere)
    }

    private func hint(_ status: SessionStatus, _ session: Session, notice: String? = nil, doing: String? = nil, home: String? = nil) -> String {
        SessionHint.text(for: session, status: status, notice: notice, doing: doing, home: home)
    }

    @Test("El estado y lo que se sabe de él")
    func texts() {
        let s = session(reply: "Listo: los tests pasan.")
        #expect(hint(.working, s, doing: "Editando Order.php") == "Trabajando: Editando Order.php")
        // Sin saber qué hace, nunca la respuesta del pedido anterior.
        #expect(hint(.working, s) == "Trabajando…")
        #expect(hint(.attention, s, notice: "Pide permiso para Bash: php artisan migrate") == "Necesita permiso: Pide permiso para Bash: php artisan migrate")
        #expect(hint(.failed, s, notice: "Anthropic está saturado") == "Se cortó: Anthropic está saturado")
        #expect(hint(.paused, s, notice: "Se libera a las 15:00") == "En pausa: Se libera a las 15:00")
        #expect(hint(.waiting, s) == "Tu turno: Listo: los tests pasan.")
        #expect(hint(.waiting, session()) == "Tu turno")
        #expect(hint(.idle, s) == "Lista")
        #expect(hint(.idle, session(.shell)) == "Abierta")
        #expect(hint(.stopping(restarting: true), s) == "Reiniciando…")
        #expect(hint(.dormant, s) == "Dormida")
    }

    @Test("Una respuesta larga queda en una línea")
    func long() {
        let text = hint(.waiting, session(reply: "Terminé.\n\n" + String(repeating: "Cambié otro archivo. ", count: 30)))
        #expect(text.hasPrefix("Tu turno: Terminé. Cambié") && text.hasSuffix("…"))
        #expect(!text.contains("\n") && text.count <= 152)
    }

    @Test("Dormida: si quedó a medias o está en otra computadora")
    func dormant() {
        #expect(hint(.dormant, session(pending: true)) == "Quedó a mitad de una tarea: sigue al abrirla")
        var arrived = session(pending: true)
        arrived.pendingWork?.onlyIfAsked = true
        #expect(hint(.dormant, arrived) == "Quedó a mitad de una tarea: sigue si tocás «Retomar» en el Inicio")
        #expect(hint(.dormant, session(pending: true, elsewhere: "x"), home: "MacBook de Ana") == "Está en MacBook de Ana")
    }
}
