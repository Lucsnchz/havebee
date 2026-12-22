import AppKit
import Foundation
import HiveCore
import Testing
@testable import HiveKit

@MainActor
@Suite("Salir de Hive")
struct AppLifecycleTests {
    /// Un store con una sesión de Claude en «Terminales», lanzada con procesos falsos.
    @MainActor
    final class QuitFixture {
        let world = TestWorld()
        let store: AppStore
        let id: UUID

        init() throws {
            store = world.makeStore()
            let branch = try #require(store.scratchProject?.branches.first)
            store.requestNewSession(branchId: branch.id, kind: .claude)
            id = try #require(store.scratchProject?.branches.first?.sessions.last?.id)
            store.activate(id)
        }
    }

    @Test("Sin nada corriendo sale sin preguntar")
    func nothingRunning() throws {
        let f = try QuitFixture()
        var asked: [String] = []
        let reply = HiveAppDelegate.terminateReply(store: f.store) { asked.append($0); return false }
        #expect(reply == .terminateNow)
        #expect(asked.isEmpty)
    }

    @Test("Con una sesión trabajando pregunta, y Cancelar no corta nada")
    func cancel() throws {
        let f = try QuitFixture()
        f.store.userInput(f.id, [13])
        let rt = try #require(f.store.runtimes[f.id])
        #expect(rt.status == .working)
        var asked: [String] = []
        let reply = HiveAppDelegate.terminateReply(store: f.store) { asked.append($0); return false }
        #expect(reply == .terminateCancel)
        #expect(asked == ["Hay una sesión trabajando"])
        #expect(rt.status == .working)
        #expect(rt.terminal != nil)
    }

    @Test("Al reiniciar para actualizar no se pregunta dos veces, y el que espera calma no corta nada")
    func restartForUpdate() throws {
        let f = try QuitFixture()
        f.store.userInput(f.id, [13])
        let rt = try #require(f.store.runtimes[f.id])
        var asked = 0
        // Salió solo y justo arrancó algo: ni pregunta ni corta.
        #expect(HiveAppDelegate.terminateReply(store: f.store, restart: .whenCalm) { _ in asked += 1; return true } == .terminateCancel)
        #expect(asked == 0 && rt.status == .working && rt.terminal != nil)
        // «Reiniciar ahora» ya dijo qué se corta.
        #expect(HiveAppDelegate.terminateReply(store: f.store, restart: .now) { _ in asked += 1; return false } == .terminateNow)
        #expect(asked == 0)
    }

    @Test("Qué se corta y qué vuelve: lo que trabaja se retoma, un permiso pendiente se corta, un comando no vuelve")
    func restartSummary() throws {
        let f = try QuitFixture()
        let name = try #require(f.store.sessionContext(f.id)?.session.name)
        #expect(f.store.restartSummary().isEmpty && !f.store.isBusyForRestart)
        f.store.userInput(f.id, [13])
        #expect(f.store.restartSummary() == RestartSummary(resuming: [name]))
        #expect(f.store.isBusyForRestart)
        // Lo que interrumpiste no se retoma solo.
        f.store.runtimes[f.id]?.manuallyInterrupted = true
        #expect(f.store.restartSummary() == RestartSummary(cut: [name]))
        f.store.runtimes[f.id]?.manuallyInterrupted = false
        f.store.handle([HiveEvent(sessionId: f.id, source: "claude", name: "Notification",
                                  payload: ["notification_type": "permission_prompt", "message": "Permiso"])])
        #expect(f.store.restartSummary() == RestartSummary(cut: [name]))
        // Terminó el turno, pero espera un build en segundo plano.
        f.store.handle([HiveEvent(sessionId: f.id, source: "claude", name: "Stop", payload: ["last_assistant_message": "Listo"])])
        #expect(!f.store.isBusyForRestart)
        f.store.runtimes[f.id]?.backgroundCommands = 1
        #expect(f.store.restartSummary() == RestartSummary(resuming: [name]))
        f.store.runtimes[f.id]?.backgroundCommands = 0
        // Un checkout en curso tampoco es momento.
        f.store.gitOperations = 1
        #expect(f.store.restartSummary().isEmpty && f.store.isBusyForRestart)
    }

    @Test("Si confirmás, sale")
    func confirm() throws {
        let f = try QuitFixture()
        f.store.userInput(f.id, [13])
        var asked = 0
        let reply = HiveAppDelegate.terminateReply(store: f.store) { _ in asked += 1; return true }
        #expect(reply == .terminateNow)
        #expect(asked == 1)
        // Antes de salir se guardó el estado.
        #expect(FileManager.default.fileExists(atPath: f.world.paths.stateFile.path))
    }
}
