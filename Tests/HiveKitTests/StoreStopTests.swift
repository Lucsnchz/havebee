import Foundation
import HiveCore
import Testing
@testable import HiveKit

/// Detener y reiniciar agentes con procesos de verdad (scripts, nunca un agente real).
@MainActor
@Suite("Store: detener y reiniciar un agente que tarda o no responde")
struct StoreStopTests {
    /// No hace caso a SIGTERM ni a SIGHUP, y lanzó algo que tampoco. Anota cada arranque en su carpeta.
    private static let stubborn = """
    trap '' TERM HUP
    (while :; do sleep 0.05; done) &
    echo "$$ $!" >> arranques
    echo listo
    while :; do sleep 0.05; done
    """

    private func ready(_ real: RealSessionStore) async throws -> SessionRuntime {
        let rt = try #require(real.store.runtimes[real.session.id])
        #expect(await waitUntil(timeout: realProcessTimeout) { rt.terminal?.fullText().contains("listo") == true })
        return rt
    }

    /// Los procesos de cada arranque: el agente y lo que lanzó.
    private func launches(_ real: RealSessionStore) -> [[pid_t]] {
        let text = (try? String(contentsOfFile: "\(real.repo.path)/arranques", encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map { $0.split(separator: " ").compactMap { pid_t($0) } }
    }

    private func isAlive(_ pid: pid_t) -> Bool { ProcessIdentity(pid: pid) != nil }

    @Test("Uno colgado: «Deteniendo…» enseguida y, al vencer el plazo, se corta con todo lo que lanzó")
    func stopsStubborn() async throws {
        let real = try await RealSessionStore(kind: .claude, script: Self.stubborn, stopGrace: 0.4)
        let rt = try await ready(real)
        let pids = try #require(launches(real).first)
        #expect(pids.count == 2 && pids.allSatisfy(isAlive))
        real.store.stop(real.session.id)
        #expect(rt.status == .stopping(restarting: false) && rt.isRunning)
        // Lo que escribas o diga mientras se cierra no lo cambia.
        real.store.userInput(real.session.id, [13])
        real.store.handle([HiveEvent(sessionId: real.session.id, source: "claude", name: "PermissionRequest", payload: ["tool_name": "Bash"])])
        #expect(rt.status == .stopping(restarting: false))
        #expect(await waitUntil(timeout: realProcessTimeout) { rt.status.isExited })
        #expect(rt.status == .exited(nil) && !rt.unseen)
        #expect(await waitUntil(timeout: realProcessTimeout) { !pids.contains(where: isAlive) })
        #expect(real.store.alert == nil && real.world.notifier.posts.isEmpty)
        #expect(launches(real).count == 1)
    }

    @Test("Uno que tarda en guardar la conversación llega a guardarla")
    func letsItSave() async throws {
        let real = try await RealSessionStore(kind: .claude, script: """
        trap '' HUP
        trap 'sleep 0.6; echo guardada > conversacion; exit 0' TERM
        echo listo
        while :; do sleep 0.05; done
        """)
        let rt = try await ready(real)
        real.store.stop(real.session.id)
        #expect(await waitUntil(timeout: realProcessTimeout) { rt.status.isExited })
        #expect(rt.status == .exited(0))
        #expect(FileManager.default.fileExists(atPath: "\(real.repo.path)/conversacion"))
    }

    @Test("Si no maneja SIGHUP, tiene el plazo entero para guardar, no la mitad")
    func savesWithinTheWholeGrace() async throws {
        let real = try await RealSessionStore(kind: .claude, script: """
        trap 'sleep 1.7; echo guardada > conversacion; exit 0' TERM
        echo listo
        while :; do sleep 0.05; done
        """, stopGrace: 3.2)
        let rt = try await ready(real)
        real.store.stop(real.session.id)
        #expect(await waitUntil(timeout: realProcessTimeout) { rt.status.isExited })
        #expect(rt.status == .exited(0))
        #expect(FileManager.default.fileExists(atPath: "\(real.repo.path)/conversacion"))
    }

    @Test("Detener y Reiniciar seguidos: vale lo último que pediste, y arranca una sola vez", arguments: [
        ["stop", "restart"], ["restart", "stop"], ["stop", "restart", "stop", "restart"], ["restart", "stop", "restart", "stop"],
        ["stop", "stop"], ["restart", "restart"],
    ])
    func lastOneWins(requests: [String]) async throws {
        let real = try await RealSessionStore(kind: .claude, script: Self.stubborn, stopGrace: 0.4)
        let rt = try await ready(real)
        let old = try #require(rt.terminal)
        for request in requests {
            if request == "stop" { real.store.stop(real.session.id) } else { real.store.relaunch(real.session.id) }
        }
        let restarts = requests.last == "restart"
        #expect(rt.status == .stopping(restarting: restarts) && rt.terminal === old)
        #expect(await waitUntil(timeout: realProcessTimeout) { !rt.status.isStopping })
        #expect(!old.isProcessRunning)
        if restarts {
            #expect(rt.status == .idle && rt.isRunning && rt.terminal !== old)
            #expect(await waitUntil(timeout: realProcessTimeout) { launches(real).count == 2 })
        } else {
            #expect(rt.status == .exited(nil) && rt.terminal === old)
        }
        // El corte del proceso viejo no alcanza al nuevo.
        try? await Task.sleep(nanoseconds: 600_000_000)
        #expect(launches(real).count == (restarts ? 2 : 1))
        #expect(rt.isRunning == restarts)
        #expect(real.store.alert == nil && real.world.notifier.posts.isEmpty)
        // Detenerla ahora, ya tranquila, también termina bien.
        real.store.stop(real.session.id)
        #expect(await waitUntil(timeout: realProcessTimeout) { rt.status == .exited(nil) })
    }

    @Test("Mientras se reinicia, lo que quedó a medias se anota para retomarlo; si lo detuviste, no")
    func pendingWork() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        rt.status = .stopping(restarting: true)
        w.event(session, "UserPromptSubmit", ["prompt": "Migrá la base"])
        #expect(rt.status == .stopping(restarting: true))
        #expect(try w.current(session).pendingWork != nil)
        w.store.stop(session.id)
        w.event(session, "PreToolUse", ["tool_name": "Bash"])
        #expect(try w.current(session).pendingWork == nil)
        #expect(w.world.notifier.posts.isEmpty)
    }

    @Test("Detener una que todavía no arrancó la deja cerrada, con cómo seguir")
    func stopWhileLaunching() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        let launches = w.world.processes.launches.count
        rt.terminal = nil
        rt.status = .dormant
        rt.isLaunching = true
        w.store.stop(session.id)
        #expect(rt.status == .exited(nil) && !rt.isLaunching)
        w.store.relaunch(session.id)
        #expect(rt.isRunning && w.world.processes.launches.count == launches + 1)
    }
}
