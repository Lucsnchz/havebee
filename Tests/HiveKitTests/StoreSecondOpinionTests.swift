import AppKit
import Foundation
import HiveCore
import Testing
@testable import HiveKit

@MainActor
@Suite("Store: segunda opinión")
struct StoreSecondOpinionTests {
    typealias Setup = AppStoreSessionTests.Setup

    /// Una sesión de Claude que ya terminó un turno.
    private func worked(_ s: Setup) throws -> UUID {
        let session = try s.newSession(.claude)
        s.store.activate(session.id)
        s.store.handle([event(s, session.id, "UserPromptSubmit", ["prompt": "Validá el stock"]),
                        event(s, session.id, "Stop", ["last_assistant_message": "Listo, valida stock"])])
        return session.id
    }

    private func event(_ s: Setup, _ id: UUID, _ name: String, _ payload: JSONValue) -> HiveEvent {
        HiveEvent(sessionId: id, source: "claude", name: name, payload: payload, launchId: s.store.runtimes[id]?.launchId)
    }

    private func files(of id: UUID, in world: TestWorld) throws -> [String: Data] {
        let files = try #require(FileManager.default.enumerator(at: world.paths.historyDir, includingPropertiesForKeys: nil))
        var result: [String: Data] = [:]
        for case let file as URL in files where file.path.contains(id.uuidString) { result[file.path] = try? Data(contentsOf: file) }
        return result
    }

    @Test("Codex opina en una sesión aparte de la misma rama, en solo lectura; la de Claude sigue igual")
    func separateSession() async throws {
        let s = try await Setup()
        let id = try worked(s)
        let original = try #require(s.store.sessionContext(id)?.session)
        let runtime = try #require(s.store.runtimes[id])
        let (terminal, launchId, status) = (runtime.terminal, runtime.launchId, runtime.status)
        let before = try files(of: id, in: s.world)
        #expect(!before.isEmpty)

        s.store.openSecondOpinion(on: id, from: .codex)
        let target = try #require(s.store.newSessionTarget)
        #expect(target.kind == .codex && target.start.permissions == .readOnly && target.start.secondOpinionOf == id)
        #expect(target.start.prompt?.contains("No modifiques archivos") == true)
        // Abrir la hoja no lanza ni crea nada.
        #expect(s.world.processes.launches.count == 1 && s.store.sessionContext(id)?.branch.sessions.count == 1)

        var start = target.start
        start.prompt = "Mirá solo los tests"
        s.store.requestNewSession(branchId: target.branchId, kind: target.kind, start: start.cleaned)
        let branch = try #require(s.store.sessionContext(id)?.branch)
        let opinion = try #require(branch.sessions.last)
        #expect(branch.sessions.count == 2 && opinion.name == "Segunda opinión" && opinion.kind == .codex)
        s.store.activate(opinion.id)
        let launch = try #require(s.world.processes.launches.last)
        #expect(s.world.processes.launches.count == 2 && launch.executable == "/fake/bin/codex")
        #expect(launch.args.suffix(2) == ["--", "Mirá solo los tests"] && launch.args.contains("read-only"))
        #expect(launch.args.contains { $0.contains("segunda opinión") && $0.contains("Listo, valida stock") })
        // El pedido no le cambia el nombre.
        #expect(s.store.sessionContext(opinion.id)?.session.name == "Segunda opinión")

        #expect(s.store.sessionContext(id)?.session == original)
        #expect(runtime.terminal === terminal && runtime.launchId == launchId && runtime.status == status)
        #expect(try files(of: id, in: s.world) == before)
    }

    @Test("No se ofrece a la misma IA, sin charla ni a quien no puede")
    func unavailable() async throws {
        let s = try await Setup()
        let quiet = try s.newSession(.claude)
        s.store.openSecondOpinion(on: quiet.id, from: .codex)
        let id = try worked(s)
        s.store.openSecondOpinion(on: id, from: .claude)
        s.store.openSecondOpinion(on: id, from: .gemini)
        #expect(s.store.newSessionTarget == nil)
    }

    @Test("Si el agente se pasó a otro worktree, la opinión se pide ahí, donde está lo que hizo")
    func drifted() async throws {
        let s = try await Setup()
        #expect(await s.store.createBranch(NewBranchRequest(projectId: s.project.id, name: "mensajes", isNew: true, base: "main", mode: .worktree)) == nil)
        let worktree = try #require(s.store.project(s.project.id)?.branches.first { $0.name == "mensajes" })
        let id = try worked(s)
        s.store.handle([event(s, id, "PostToolUse", ["tool_name": "Bash", "cwd": .string(try #require(worktree.worktreePath))])])
        s.store.openSecondOpinion(on: id, from: .codex)
        #expect(s.store.newSessionTarget?.branchId == worktree.id)
    }

    @Test("Un checkout cancelado guarda lo escrito para esa opinión, no para una sesión nueva")
    func cancelledCheckout() async throws {
        let s = try await Setup()
        let id = try worked(s)
        let main = try #require(s.store.sessionContext(id)?.branch)
        s.store.processExited(id, terminal: try #require(s.store.runtimes[id]?.terminal), code: 0)
        s.repo.sh("git switch -q -c fix")
        await s.store.refreshGitNow()
        s.store.openSecondOpinion(on: id, from: .codex)
        var start = try #require(s.store.newSessionTarget?.start)
        start.prompt = "Mirá solo los tests"
        s.store.requestNewSession(branchId: main.id, kind: .codex, start: start)
        #expect(s.store.pendingCheckout?.after == .createSession(.codex, start))
        s.store.cancelCheckout(try #require(s.store.pendingCheckout))
        #expect(s.store.pendingCheckout == nil)
        #expect(s.store.undoAction?.message == "Guardé tu pedido: vuelve cuando pidas otra vez la segunda opinión")
        #expect(s.store.restartSummary().unsent == ["el pedido para la rama main"])
        s.store.openNewSession(branchId: main.id, kind: .codex)
        #expect(s.store.newSessionTarget?.start == SessionStart())
        s.store.openSecondOpinion(on: id, from: .codex)
        #expect(s.store.newSessionTarget?.start == start)
        // El que viene escrito no es tuyo: no hay nada que perder.
        start.prompt = AgentHandoff.secondOpinionPrompt
        s.store.requestNewSession(branchId: main.id, kind: .codex, start: start)
        s.store.cancelCheckout(try #require(s.store.pendingCheckout))
        #expect(s.store.restartSummary().unsent.isEmpty)
        // Y a la de una charla archivada no se puede volver.
        start.prompt = "Mirá solo los tests"
        s.store.requestNewSession(branchId: main.id, kind: .codex, start: start)
        s.store.cancelCheckout(try #require(s.store.pendingCheckout))
        #expect(!s.store.restartSummary().unsent.isEmpty)
        s.store.archive(id)
        #expect(s.store.restartSummary().unsent.isEmpty)
    }
}
