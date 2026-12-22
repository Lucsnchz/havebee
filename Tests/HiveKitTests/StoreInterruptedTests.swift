import Foundation
import HiveCore
import Testing
@testable import HiveKit

@MainActor
@Suite("Store: retomar desde el Inicio lo que quedó a medias")
struct StoreInterruptedTests {
    private typealias Entry = HomeWorld.Entry

    private func state(_ w: HomeWorld, _ name: String) throws -> AppStore.InterruptedState {
        let ctx = try #require(w.store.sessionContext(w.id(name)))
        return w.store.interruptedState(ctx.session, branch: ctx.branch, project: ctx.project)
    }

    private var interrupted: (HomeWorld) -> [String] {
        { w in w.groups.first { $0.isInterrupted }?.items.map(\.session.name) ?? [] }
    }

    @Test("Solo las que se cortaron trabajando acá: ni las que terminaron, ni las archivadas, ni las de otra computadora")
    func group() throws {
        let w = try HomeWorld([
            Entry(project: "a", session: "Cortada", pending: true),
            Entry(project: "a", session: "Terminada", reply: "Listo."),
            Entry(project: "b", session: "En la otra Mac", pending: true, configure: { $0.elsewhere = "MacBook" }),
            Entry(project: "b", session: "Archivada", pending: true, configure: { $0.archivedAt = Snapshot.now }),
        ])
        #expect(interrupted(w) == ["Cortada"])
        #expect(w.groups.map(\.title) == ["Quedaron a medias", "Recientes"])
        w.set("Cortada", .working)
        #expect(interrupted(w) == [])
    }

    @Test("«Retomar las 3»: cada una arranca una sola vez con el mensaje de continuación, sin sacarte del Inicio", arguments: [false, true])
    func resumeAll(background: Bool) async throws {
        let names = ["Uno", "Dos", "Tres"]
        let w = try HomeWorld(names.map { Entry(project: $0, session: $0, pending: true) }, launchesInBackground: background)
        let ids = names.map(w.id)
        w.store.resumeInterrupted(ids)
        #expect(w.store.undoAction?.message == "Retomando 3 tareas")
        #expect(try state(w, "Tres") == .resuming)
        w.store.resumeInterrupted(ids) // dos clics
        w.store.activate(ids[2]) // y la abrís mientras espera su turno
        #expect(await waitUntil { w.store.resuming.isEmpty && w.store.resumeTask == nil })
        w.store.resumeInterrupted(ids)
        #expect(w.store.resuming.isEmpty)
        #expect(w.world.processes.launches.count == 3)
        for (index, name) in names.enumerated() {
            #expect(w.world.processes.launches.filter { $0.args.contains("c-\(index)") && $0.args.last == InterruptedWork.prompt }.count == 1, "\(name)")
            #expect(w.runtime(name).status == .working)
        }
        #expect(w.store.selection == nil)
        #expect(interrupted(w) == [])
    }

    @Test("Si falta la conversación de una, no la abre en blanco: queda en el grupo con el motivo y se dice al final", arguments: [false, true])
    func missingConversation(background: Bool) async throws {
        let w = try HomeWorld([Entry(project: "a", session: "Uno", pending: true), Entry(project: "b", session: "Dos", pending: true)],
                              launchesInBackground: background)
        try FileManager.default.removeItem(at: w.world.dir.url.appendingPathComponent("claude/projects/example/c-1.jsonl"))
        w.store.resumeInterrupted([w.id("Uno"), w.id("Dos")])
        #expect(await waitUntil { w.store.resuming.isEmpty && w.store.resumeTask == nil })
        #expect(w.world.processes.launches.count == 1)
        #expect(w.runtime("Uno").status == .working && w.runtime("Dos").status == .dormant)
        #expect(w.store.undoAction?.message == "Retomé una tarea. No encontré la conversación de «Dos».")
        #expect(w.store.alert == nil)
        #expect(interrupted(w) == ["Dos"])
        #expect(try state(w, "Dos") == .blocked("no encuentro su conversación: al abrirla empieza una nueva"))
        #expect(w.store.sessionContext(w.id("Dos"))?.session.pendingWork != nil)
        // Al abrirla vos, empieza de nuevo a la vista.
        w.store.activate(w.id("Dos"))
        #expect(await waitUntil { w.runtime("Dos").status == .idle })
        #expect(interrupted(w) == [] && !w.runtime("Dos").lostConversation)
    }

    @Test("La que ya había terminado cuando se cerró Havebee no se abre ni sigue figurando a medias")
    func alreadyFinished() async throws {
        let w = try HomeWorld([Entry(project: "a", session: "Uno", pending: true), Entry(project: "b", session: "Dos", pending: true)])
        w.world.dir.write("claude/projects/example/c-1.jsonl", """
        {"type":"assistant","timestamp":"\(ISO8601DateFormatter().string(from: Snapshot.now))","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"Listo"}]}}

        """)
        w.store.resumeInterrupted([w.id("Uno"), w.id("Dos")])
        #expect(await waitUntil { w.store.resuming.isEmpty && w.store.resumeTask == nil })
        #expect(w.world.processes.launches.count == 1)
        #expect(w.store.undoAction?.message == "Retomé una tarea. «Dos» ya no tenía nada pendiente.")
        #expect(interrupted(w) == [] && w.runtime("Dos").status == .dormant)
        #expect(w.groups.last?.items.contains { $0.session.name == "Dos" } == true)
    }

    @Test("La que está en una rama sin checkout no se retoma, y dice por qué")
    func inactiveBranch() async throws {
        let w = try HomeWorld([
            Entry(project: "tienda", session: "Activa", pending: true),
            Entry(project: "tienda", session: "En otra rama", pending: true, branch: "checkout-nuevo"),
        ])
        #expect(try state(w, "En otra rama") == .blocked("la carpeta está en «main»"))
        #expect(try state(w, "En otra rama").text == "Quedó a mitad de una tarea, pero la carpeta está en «main».")
        w.store.resumeInterrupted([w.id("Activa"), w.id("En otra rama")])
        #expect(w.store.undoAction?.message == "Retomando la tarea interrumpida")
        #expect(await waitUntil { w.store.resuming.isEmpty })
        #expect(w.world.processes.launches.count == 1)
        #expect(interrupted(w) == ["En otra rama"])
    }

    @Test("Una rama que se quita, se prepara o perdió su carpeta tampoco")
    func otherBlocks() throws {
        let w = try HomeWorld([Entry(project: "tienda", session: "Cortada", pending: true)])
        let ctx = try #require(w.store.sessionContext(w.id("Cortada")))
        w.store.removingBranches = [ctx.branch.id]
        #expect(try state(w, "Cortada") == .blocked("la rama se está quitando"))
        w.store.removingBranches = []
        w.store.projects.updateBranch(ctx.branch.id) { $0.setupCommand = "npm ci" }
        #expect(try state(w, "Cortada") == .blocked("la rama todavía se está preparando"))
        w.store.projects.updateBranch(ctx.branch.id) {
            $0.setupCommand = nil
            $0.mode = .worktree
            $0.worktreePath = "/no/existe"
        }
        w.store.missingWorktrees = ["/no/existe"]
        #expect(try state(w, "Cortada") == .blocked("no encuentro la carpeta de la rama"))
    }

    @Test("Antes de que git confirme la rama espera, y si la carpeta quedó en otra no manda la tarea ahí")
    func unconfirmedHead() async throws {
        let world = TestWorld(), repo = GitRepo(), moved = GitRepo(name: "movido")
        let first = world.makeStore()
        var ids: [UUID] = []
        for path in [repo.path, moved.path] {
            await first.addProject(at: path)
            let project = try #require(first.repoProjects.first { samePath($0.path, path) })
            first.createSession(branchId: project.branches[0].id, kind: .claude)
            let session = try #require(first.project(project.id)?.allSessions.last)
            first.activate(session.id)
            let agent = try #require(first.sessionContext(session.id)?.session.agentSessionId)
            world.dir.write("claude/projects/example/\(agent).jsonl", "{}\n")
            first.handle([HiveEvent(sessionId: session.id, source: "claude", name: "UserPromptSubmit", payload: ["prompt": "Arreglá el login"])])
            ids.append(session.id)
        }
        first.select(nil)
        first.shutdown()
        moved.sh("git checkout -q -b otra")
        #expect(world.processes.launches.count == 2)

        let store = world.makeStore()
        store.resumeInterrupted(ids)
        #expect(await waitUntil { store.resumeTask == nil })
        #expect(store.resuming == ids)
        #expect(world.processes.launches.count == 2)
        await store.confirmSavedHeads()
        #expect(await waitUntil { store.resuming.isEmpty && store.resumeTask == nil })
        #expect(world.processes.launches.count == 3)
        #expect(store.runtimes[ids[0]]?.status == .working)
        #expect(store.runtimes[ids[1]]?.status == .dormant)
        let ctx = try #require(store.sessionContext(ids[1]))
        #expect(ctx.session.pendingWork != nil)
        #expect(store.interruptedState(ctx.session, branch: ctx.branch, project: ctx.project) == .blocked("la carpeta está en «otra»"))
    }

    @Test("Si git no responde no queda esperando para siempre: dice por qué")
    func gitProblem() async throws {
        let w = try HomeWorld([Entry(project: "tienda", session: "Cortada", pending: true)], confirmed: false)
        let project = try #require(w.store.repoProjects.first)
        w.store.resumeInterrupted([w.id("Cortada")])
        #expect(await waitUntil { w.store.resumeTask == nil })
        #expect(try state(w, "Cortada") == .resuming)
        w.store.gitProblems = [project.id: GitProblem(message: "git: falta aceptar la licencia")]
        w.store.continueResuming()
        #expect(await waitUntil { w.store.resuming.isEmpty })
        #expect(try state(w, "Cortada") == .blocked("git no responde en este proyecto"))
        #expect(w.world.processes.launches.isEmpty)
    }

    @Test("Sin el agente instalado o sin la carpeta avisa una vez, y la tarea sigue pendiente")
    func missingAgentOrFolder() async throws {
        let w = try HomeWorld([
            Entry(project: "a", session: "Uno", pending: true), Entry(project: "b", session: "Dos", pending: true),
        ])
        w.world.processes.installed = []
        w.store.resumeInterrupted([w.id("Uno"), w.id("Dos")])
        #expect(await waitUntil { w.store.resuming.isEmpty })
        #expect(w.store.alerts.map(\.title) == ["Claude Code no está instalado"])
        #expect(interrupted(w) == ["Uno", "Dos"])

        w.store.alert = nil
        w.world.processes.installed = ["claude"]
        try FileManager.default.removeItem(atPath: #require(w.store.repoProjects.first { $0.name == "a" }).path)
        w.store.resumeInterrupted([w.id("Uno"), w.id("Dos")])
        #expect(await waitUntil { w.store.resuming.isEmpty })
        #expect(w.store.alerts.map(\.title) == ["No encuentro la carpeta de «a»"])
        #expect(interrupted(w) == ["Uno"])
    }
}
