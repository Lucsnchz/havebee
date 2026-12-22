import Foundation
import HiveCore
import Testing

@Suite("Contestar sin abrir la sesión")
struct ReplyGateTests {
    private func gate(_ status: SessionStatus, running: Bool = true, tellsPermission: Bool = true, unsent: Bool = false) -> ReplyGate {
        ReplyGate(status: status, running: running, tellsPermission: tellsPermission, hasUnsentText: unsent)
    }

    @Test("Solo cuando terminó su turno o se cortó; en lo demás dice por qué no")
    func statuses() {
        #expect(gate(.waiting) == .open && gate(.failed) == .open)
        #expect(ReplyGate.open.reason == nil)
        #expect(gate(.attention) == .permission)
        #expect(gate(.paused) == .paused)
        #expect(gate(.working) == .working)
        #expect(gate(.idle) == .starting)
        #expect(gate(.exited(0)) == .closed && gate(.crashed(1)) == .closed)
        for status in [SessionStatus.waiting, .failed, .attention, .working] { #expect(gate(status, running: false) == .closed) }
        for closed in [ReplyGate.closed, .permission, .paused, .working, .starting, .unsent, .unsure] {
            #expect(closed.reason?.isEmpty == false, "\(closed)")
        }
    }

    @Test("No se pega a lo que dejaste escrito en la terminal, ni se confía de un agente que no avisa sus permisos")
    func unsafe() {
        #expect(gate(.waiting, unsent: true) == .unsent)
        #expect(gate(.waiting, tellsPermission: false) == .unsure)
        // El permiso pesa más que lo que haya escrito.
        #expect(gate(.attention, unsent: true) == .permission)
    }

    @Test("La última respuesta entera; ninguna si el pedido que le sigue se cortó")
    func lastReply() {
        func entry(_ role: HistoryEntry.Role, _ text: String) -> HistoryEntry { HistoryEntry(date: Date(timeIntervalSince1970: 0), role: role, text: text) }
        let long = String(repeating: "Un renglón de la respuesta.\n", count: 60)
        #expect(HistoryExport.lastReply([]) == nil)
        #expect(HistoryExport.lastReply([entry(.user, "hola"), entry(.assistant, "corta"), entry(.user, "otra"), entry(.assistant, long)]) == long)
        // Los avisos automáticos y las divisorias no son un pedido tuyo.
        #expect(HistoryExport.lastReply([entry(.assistant, long), entry(.system, "terminó un comando"), entry(.marker, "/compact")]) == long)
        #expect(HistoryExport.lastReply([entry(.assistant, long), entry(.user, "seguí"), entry(.marker, "⚠︎ Se cortó: overloaded")]) == nil)
    }
}
