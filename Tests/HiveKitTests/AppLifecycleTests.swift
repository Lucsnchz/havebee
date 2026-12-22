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
        // En pausa por el límite, Claude está esperando: reiniciar solo lo cortaría.
        f.store.handle([HiveEvent(sessionId: f.id, source: "claude", name: "StopFailure", payload: ["error": "rate_limit"])])
        #expect(f.store.restartSummary() == RestartSummary(resuming: [name]) && f.store.isBusyForRestart)
        f.store.handle([HiveEvent(sessionId: f.id, source: "claude", name: "UserPromptSubmit", payload: [:])])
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
    }

    @Test("Una que pregunta algo antes de empezar con tu pedido también se corta", arguments: [SessionKind.claude, .codex])
    func restartStalled(kind: SessionKind) throws {
        let w = TestWorld(), store = w.makeStore()
        store.requestNewSession(branchId: try #require(store.scratchProject?.branches.first).id, kind: kind, start: SessionStart(prompt: "Revisá el checkout"))
        let session = try #require(store.scratchProject?.allSessions.last)
        store.activate(session.id)
        for _ in 0..<8 { w.advance(1); store.tick() }
        #expect(store.runtimes[session.id]?.notice == AppStore.startStalledNotice)
        #expect(store.restartSummary().cut.count == 1 && store.isBusyForRestart)
        // Cuando empieza y termina, ya no hay nada que cortar.
        store.handle([HiveEvent(sessionId: session.id, source: kind.rawValue, name: "UserPromptSubmit", payload: [:])])
        store.handle([HiveEvent(sessionId: session.id, source: kind.rawValue, name: "Stop", payload: [:])])
        if kind == .claude { #expect(!store.isBusyForRestart) }
    }

    @Test("Lo que hace Havebee por su cuenta también se dice y se espera: git, un clon, un envío a otra computadora")
    func restartOperations() throws {
        let f = try QuitFixture()
        let store = f.store
        func expectBusy(_ operations: [String], _ comment: Comment? = nil) {
            #expect(store.restartSummary() == RestartSummary(operations: operations), comment)
            #expect(store.isBusyForRestart == !operations.isEmpty, comment)
        }
        expectBusy([])
        // Un checkout y un worktree que se está borrando.
        store.gitOperations = 1
        expectBusy(["una operación de git"])
        store.removingBranches = [UUID()]
        expectBusy(["2 operaciones de git"])
        store.gitOperations = 0
        store.removingBranches = []

        let away = AwayProject(id: UUID(), name: "tienda", color: nil, remote: "git@github.com:a/tienda.git", folder: "/tmp/tienda", sessions: 0)
        store.awayProjects = [away]
        store.cloningAway = [away.id]
        expectBusy(["el clon de «tienda»"])
        // Lo ocultaste mientras se clonaba: el clon sigue.
        store.awayProjects = []
        expectBusy(["un clon"])
        store.cloningAway = []

        store.sendingAway = [f.id]
        store.handoffProgress = HandoffProgress(phase: .working("Cerrando las sesiones…"))
        expectBusy(["un envío a otra computadora"])
        store.sendingAway = []
        store.handoffProgress = HandoffProgress(phase: .downloading)
        expectBusy(["las sesiones que estás trayendo"])
        // Ya está en la carpeta: la sube iCloud, con Havebee abierto o cerrado.
        store.handoffProgress = HandoffProgress(phase: .uploading(uploaded: 1, total: 2))
        expectBusy([])
    }

    @Test("Lo que escribiste sin mandar se dice y se espera; contestar un permiso no cuenta")
    func restartDraft() throws {
        let f = try QuitFixture()
        let name = try #require(f.store.sessionContext(f.id)?.session.name)
        func type(_ text: String) { f.store.userInput(f.id, Array(text.utf8)[...]) }
        type("Quiero que cambies el checkout")
        #expect(f.store.restartSummary() == RestartSummary(unsent: [name]) && f.store.isBusyForRestart)
        // Se manda, y mientras trabaja escribís lo que sigue.
        type("\r")
        #expect(f.store.restartSummary() == RestartSummary(resuming: [name]))
        type("y después los tests")
        #expect(f.store.restartSummary() == RestartSummary(resuming: [name], unsent: [name]))
        type("\u{15}")
        f.store.handle([HiveEvent(sessionId: f.id, source: "claude", name: "Notification",
                                  payload: ["notification_type": "permission_prompt", "message": "Permiso"])])
        type("no, mejor otra cosa")
        #expect(f.store.restartSummary() == RestartSummary(cut: [name]))
        // Reiniciada, el agente arranca con la entrada vacía.
        f.store.handle([HiveEvent(sessionId: f.id, source: "claude", name: "Stop", payload: ["last_assistant_message": "Listo"])])
        type("algo más")
        #expect(f.store.restartSummary() == RestartSummary(unsent: [name]))
        f.store.stop(f.id)
        f.store.relaunch(f.id)
        #expect(f.store.runtimes[f.id]?.isRunning == true && !f.store.isBusyForRestart)
    }

    @Test("⌘Q también pregunta si dejaste algo escrito sin mandar, y dice dónde; con todo mandado, sale")
    func quitWithUnsentText() throws {
        let f = try QuitFixture()
        let store = f.store
        let name = try #require(store.sessionContext(f.id)?.session.name)
        var asked: [String] = []
        func quit() -> NSApplication.TerminateReply { HiveAppDelegate.terminateReply(store: store) { asked.append($0); return false } }

        store.openHomeReply(f.id)
        store.homeReplies.text = "Dale, pero antes"
        store.homeReplies.close()
        #expect(quit() == .terminateCancel && asked == ["Hay un texto sin mandar"])
        // Sin nada corriendo no habla de cortar ni de retomar.
        #expect(QuitWarning.detail(store.restartSummary()) == "Se pierde lo que escribiste sin mandar en «\(name)».")
        store.homeReplies.manyText = "Seguí"
        #expect(quit() == .terminateCancel && asked.last == "Hay 2 textos sin mandar")
        f.store.userInput(f.id, [13])
        #expect(quit() == .terminateCancel && asked.last == "Hay una sesión trabajando y 2 textos sin mandar")
        let detail = QuitWarning.detail(store.restartSummary())
        #expect(detail.hasPrefix("Si salís, lo que está corriendo se corta. Se pierde lo que escribiste sin mandar en «\(name)» y «Responder a varias». Al volver a abrir"))
        #expect(QuitWarning.detail(RestartSummary(resuming: [name])).hasPrefix("Si salís se cortan. Al volver a abrir"))

        f.store.handle([HiveEvent(sessionId: f.id, source: "claude", name: "Stop", payload: ["last_assistant_message": "Listo"])])
        store.homeReplies.manyText = ""
        store.openHomeReply(f.id)
        store.homeReplies.text = ""
        store.homeReplies.close()
        asked = []
        #expect(quit() == .terminateNow && asked.isEmpty)
    }

    @Test("Con una hoja o una alerta abierta tampoco es momento")
    func restartWithSheet() throws {
        let f = try QuitFixture()
        let store = f.store
        let project = try #require(store.scratchProject)
        let sheets: [(open: () -> Void, close: () -> Void)] = [
            ({ store.newBranchTarget = NewBranchTarget(id: project.id) }, { store.newBranchTarget = nil }),
            ({ store.customizeTarget = CustomizeTarget(id: project.id) }, { store.customizeTarget = nil }),
            ({ store.alert = AppAlert(title: "No pude", message: "") }, { store.alert = nil }),
            ({ store.showSwitcher = true }, { store.showSwitcher = false }),
        ]
        for sheet in sheets {
            sheet.open()
            #expect(store.isBusyForRestart && store.restartSummary() == RestartSummary())
            sheet.close()
            #expect(!store.isBusyForRestart)
        }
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
