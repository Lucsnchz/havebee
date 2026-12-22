import Foundation
import HiveCore
import Observation
import Testing
@testable import HiveKit

@MainActor
@Suite("Store: qué está haciendo cada agente")
struct StoreActivityTests {
    private func card(_ w: AgentNoticeWorld, _ session: Session, _ rt: SessionRuntime) throws -> String {
        SessionCard.summary(session: try w.current(session), branchName: "main", runtime: rt).text
    }

    @Test("La tarjeta cuenta el pedido, cada herramienta y la respuesta; nunca la del pedido anterior")
    func cardWhileWorking() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Exportá el PDF"])
        #expect(try card(w, session, rt) == "Tu pedido: Exportá el PDF")
        w.event(session, "Stop", ["last_assistant_message": "El PDF ya sale con el logo."])
        #expect(try card(w, session, rt) == "El PDF ya sale con el logo." && rt.doing == nil)

        w.world.advance(60)
        w.event(session, "UserPromptSubmit", ["prompt": "Ahora el Excel"])
        #expect(try card(w, session, rt) == "Tu pedido: Ahora el Excel")
        w.world.advance(5)
        w.event(session, "PreToolUse", ["tool_name": "Edit", "tool_use_id": "1", "tool_input": ["file_path": "/c/Export.php"]])
        #expect(try card(w, session, rt) == "Editando Export.php")
        w.event(session, "PostToolUse", ["tool_name": "Edit", "tool_use_id": "1"])
        w.world.advance(10)
        w.store.tick()
        // La terminal sigue viva: sin salida desde hace 10 segundos ya no figura trabajando.
        #expect(rt.status == .waiting && rt.doing == nil)
    }

    @Test("Muchas herramientas en un segundo: un solo cambio a la vista, y después queda la última")
    func throttled() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Revisá todo"])
        w.world.advance(2)
        // Lo demás de la app (los proyectos, las otras sesiones) no se entera.
        withObservationTracking { _ = w.store.projects; _ = w.store.runtimes } onChange: { Issue.record("Se redibuja toda la app") }
        var seen = [rt.doing]
        for i in 0..<40 {
            for name in ["PreToolUse", "PostToolUse"] {
                w.event(session, name, ["tool_name": "Read", "tool_use_id": .string("\(i)"), "tool_input": ["file_path": .string("/c/\(i).php")]])
                if seen.last != rt.doing { seen.append(rt.doing) }
            }
        }
        #expect(seen == ["Tu pedido: Revisá todo", "Leyendo 0.php"])
        w.world.advance(1)
        rt.lastOutput = Date().addingTimeInterval(3600)
        w.store.tick()
        #expect(rt.doing == "Leyendo 39.php")
        w.world.advance(AgentActivity.linger)
        w.store.tick()
        #expect(rt.doing == AgentActivity.thinking)
    }

    @Test("Un permiso lo deja en el medio; al aprobarlo sigue diciendo qué hacía. Esc lo borra")
    func permission() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        let migrate: JSONValue = ["tool_name": "Bash", "tool_use_id": "1", "tool_input": ["command": "php artisan migrate"]]
        w.event(session, "UserPromptSubmit", ["prompt": "Migrá"])
        w.world.advance(1)
        w.event(session, "PreToolUse", migrate)
        w.event(session, "PermissionRequest", migrate)
        #expect(try card(w, session, rt) == "Pide permiso para Bash: php artisan migrate" && rt.doing == nil)
        w.store.userInput(session.id, [13][...])
        #expect(try card(w, session, rt) == "Corriendo php artisan migrate")
        w.store.userInput(session.id, [27][...])
        #expect(rt.status == .waiting)
        w.store.userInput(session.id, [13][...]) // otro pedido: su hook todavía no llegó
        #expect(try card(w, session, rt) == "Trabajando en lo que le pediste.")
    }

    @Test("Con subagentes en segundo plano dice que los espera, sin contar los pasos de ellos")
    func background() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Revisá todo"])
        w.event(session, "Stop", ["last_assistant_message": "Lancé dos.", "background_tasks": [["type": "subagent"], ["type": "subagent"]]])
        #expect(rt.status == .working && rt.doing == "Espera 2 tareas en segundo plano")
        w.world.advance(5)
        w.event(session, "PreToolUse", ["tool_name": "Bash", "agent_id": "sub-1", "tool_input": ["command": "npm test"]])
        #expect(rt.doing == "Espera 2 tareas en segundo plano")
    }

    @Test("Codex trabajando: solo lo que se sabe, sin la respuesta anterior ni el título que anima")
    func codex() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        w.event(session, "notify", ["type": "agent-turn-complete", "thread-id": "t-1", "last-assistant-message": "Los tests pasan."])
        #expect(try card(w, session, rt) == "Los tests pasan.")
        w.store.userInput(session.id, [13][...])
        rt.title = "⠋ tienda"
        #expect(rt.status == .working && rt.doing == nil)
        #expect(try card(w, session, rt) == "Trabajando en lo que le pediste.")
    }
}
