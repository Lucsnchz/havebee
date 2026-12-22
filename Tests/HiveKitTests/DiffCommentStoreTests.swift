import AppKit
import Foundation
import HiveCore
import Testing
@testable import HiveKit

@MainActor
@Suite("Comentarios del diff: juntarlos y mandarlos", .serialized)
struct DiffCommentStoreTests {
    typealias Fixture = ReplySenderTests.ReplyFixture

    let lines = [DiffLine(id: 3, kind: .added, oldNumber: nil, newNumber: 11, text: "$b = 2;"),
                 DiffLine(id: 4, kind: .added, oldNumber: nil, newNumber: 12, text: "return $b;")]

    /// La sesión corriendo, ya lista para recibir un pegado.
    func ready(_ f: Fixture) async throws -> (HiveTerminalView, () -> [UInt8]) {
        let (terminal, sent) = try f.launch()
        terminal.feed(text: "\u{1B}[?2004h")
        #expect(await waitUntil { terminal.terminalStateSnapshot().bracketedPasteMode })
        f.store.handle([HiveEvent(sessionId: f.session.id, source: "claude", name: "SessionStart", payload: ["source": "startup"])])
        return (terminal, sent)
    }

    // MARK: - Mandar

    @Test("Un mensaje de varias líneas llega como un solo pedido: un pegado entre corchetes y un Enter")
    func deliversOneMessage() async throws {
        let f = try Fixture()
        let (_, sent) = try await ready(f)
        let text = DiffCommentMessage.text([DiffComment(path: "a.php", staged: false, lines: lines, note: "Uno\ny dos"),
                                            DiffComment(path: "b.php", staged: false, lines: lines, note: "Tres")])
        #expect(text.contains("\n"))
        async let delivery = ReplySender.deliver(text, to: f.session.id, store: f.store, submitDelay: .milliseconds(150))
        #expect(await waitUntil { !sent().isEmpty })
        #expect(sent() == ReplySender.pasteStart + Array(text.utf8) + ReplySender.pasteEnd, "el Enter todavía no")
        #expect(f.store.runtimes[f.session.id]?.status == .idle, "los saltos de línea no mandan nada")
        #expect(await delivery == .sent)
        #expect(sent() == ReplySender.pasteStart + Array(text.utf8) + ReplySender.pasteEnd + [13])
        #expect(sent().filter { $0 == 13 }.count == 1)
        #expect(f.store.runtimes[f.session.id]?.status == .working)
        // No te saca de donde estás.
        #expect(f.store.selection == nil && f.store.alert == nil)
    }

    @Test("Con un permiso pendiente, en pausa, cerrada o arrancando no escribe nada")
    func blocked() async throws {
        let f = try Fixture()
        func deliver() async -> ReplySender.Delivery { await ReplySender.deliver("uno\ndos", to: f.session.id, store: f.store, submitDelay: .zero) }
        #expect(await deliver() == .blocked(.closed))
        let (_, sent) = try f.launch()
        #expect(await deliver() == .blocked(.starting))
        let rt = try #require(f.store.runtimes[f.session.id])
        rt.status = .attention
        #expect(await deliver() == .blocked(.permission))
        rt.status = .paused
        #expect(await deliver() == .blocked(.limit))
        #expect(await ReplySender.deliver("x", to: UUID(), store: f.store) == .blocked(.missing))
        #expect(sent().isEmpty)
        #expect(f.pasteboard.string(forType: .string) == nil && f.store.alert == nil && f.store.selection == nil)
    }

    @Test("Recién abierta o retomada, no se le escribe hasta que avisa que arrancó: puede estar preguntando algo",
          arguments: [SessionKind.claude, .codex, .grok])
    func waitsForTheAgent(kind: SessionKind) async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(kind)
        var sent: [UInt8] = []
        func deliver(evenIfSilent: Bool = false) async -> ReplySender.Delivery {
            await ReplySender.deliver("uno\ndos", to: session.id, store: w.store, submitDelay: .zero, evenIfSilent: evenIfSilent)
        }
        /// La terminal de esta ejecución ya lee lo que se le pega, pero el agente todavía no avisó nada.
        func readsPaste() async throws {
            let terminal = try #require(rt.terminal)
            sent = []
            let original = terminal.onUserInput
            terminal.onUserInput = { data in
                sent += data
                original?(data)
            }
            terminal.feed(text: "\u{1B}[?2004h")
            #expect(await waitUntil { terminal.terminalStateSnapshot().bracketedPasteMode })
        }
        try await readsPaste()
        #expect(await deliver() == .blocked(.starting))
        // Pasó un rato y sigue sin avisar: tampoco se contesta a ciegas.
        w.world.advance(ReplySender.startupTime)
        #expect(await deliver() == .blocked(.silent))
        #expect(sent.isEmpty && rt.status == .idle)
        try w.started(session)
        #expect(await deliver() == .sent)
        #expect(sent == ReplySender.pasteStart + Array("uno\ndos".utf8) + ReplySender.pasteEnd + [13])

        // Retomada: espera a que avise otra vez, y ya quieta y lista se le puede mandar enseguida.
        w.store.relaunch(session.id)
        try await readsPaste()
        #expect(await deliver() == .blocked(.starting) && sent.isEmpty)
        try w.started(session)
        #expect(await deliver() == .sent && sent.last == 13)
    }

    @Test("A un agente que nunca avisa se le puede mandar igual, pero no encima de un permiso")
    func evenIfSilent() async throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.codex)
        let terminal = try #require(rt.terminal)
        // Sin leer lo que se le pega, se perderían los saltos de línea.
        #expect(await ReplySender.deliver("x", to: session.id, store: w.store, submitDelay: .zero, evenIfSilent: true) == .blocked(.starting))
        terminal.feed(text: "\u{1B}[?2004h")
        #expect(await waitUntil { terminal.terminalStateSnapshot().bracketedPasteMode })
        rt.status = .attention
        #expect(await ReplySender.deliver("x", to: session.id, store: w.store, submitDelay: .zero, evenIfSilent: true) == .blocked(.permission))
        rt.status = .idle
        #expect(await ReplySender.deliver("x", to: session.id, store: w.store, submitDelay: .zero, evenIfSilent: true) == .sent)
    }

    @Test("Si pide permiso justo antes del Enter, el Enter no va")
    func permissionInBetween() async throws {
        let f = try Fixture()
        let (_, sent) = try await ready(f)
        async let delivery = ReplySender.deliver("uno\ndos", to: f.session.id, store: f.store, submitDelay: .milliseconds(200))
        #expect(await waitUntil { !sent().isEmpty })
        f.store.runtimes[f.session.id]?.status = .attention
        #expect(await delivery == .unsubmitted(.permission))
        #expect(!sent().contains(13))
    }

    // MARK: - Juntar

    @Test("Empezar otro comentario guarda el que estabas escribiendo; uno vacío no queda")
    func drafts() throws {
        let review = DiffReview()
        review.start(path: "a.php", staged: false, lines: [])
        #expect(review.draft == nil)
        review.start(path: "a.php", staged: false, lines: [lines[0]])
        #expect(review.hasBlankDraft && review.all.isEmpty)
        review.start(path: "a.php", staged: false, lines: [lines[1]])
        #expect(review.comments.isEmpty)
        review.note = "Falta validar"
        #expect(review.all.map(\.note) == ["Falta validar"] && review.comments.isEmpty && !review.hasBlankDraft)
        review.reselect(lines)
        #expect(review.note == "Falta validar")
        review.start(path: "b.php", staged: true, lines: [lines[0]])
        #expect(review.comments.map(\.path) == ["a.php"] && review.comments[0].lines == lines)
        #expect(review.note.isEmpty)
        review.cancelDraft()
        #expect(review.all.count == 1 && review.draft == nil)
    }

    @Test("Editar cambia el mismo comentario; borrar el texto no lo pierde")
    func editing() throws {
        let review = DiffReview()
        for note in ["uno", "dos"] {
            review.start(path: "a.php", staged: false, lines: lines)
            review.note = note
            review.saveDraft()
        }
        let first = review.comments[0].id
        review.edit(first)
        #expect(review.note == "uno")
        review.note = "uno, mejor"
        #expect(review.all.map(\.note) == ["uno, mejor", "dos"])
        review.saveDraft()
        #expect(review.comments.map(\.note) == ["uno, mejor", "dos"] && review.comments[0].id == first)
        review.edit(first)
        review.note = "  "
        review.saveDraft()
        #expect(review.comments.map(\.note) == ["uno, mejor", "dos"])
        review.edit(first)
        review.remove([first])
        #expect(review.comments.map(\.note) == ["dos"] && review.draft == nil)
    }

    @Test("Los que quedaron escritos en una sesión se recuerdan hasta sacarlos de acá, y el aviso dice qué hacer")
    func written() {
        let review = DiffReview(), session = UUID()
        for note in ["uno", "dos"] {
            review.start(path: "a.php", staged: false, lines: lines)
            review.note = note
            review.saveDraft()
        }
        review.markWritten(in: session)
        #expect(review.written?.session == session && review.written?.comments.count == 2)
        review.remove([review.comments[0].id])
        #expect(review.written?.comments == Set(review.comments.map(\.id)))
        review.remove([review.comments[0].id])
        #expect(review.written == nil)

        func text(_ obstacle: ReplySender.Obstacle?, isThere: Bool = true) -> String { DiffCommentBar.writtenText(in: "«A»", obstacle: obstacle, isThere: isThere) }
        #expect(text(.permission) == "Los comentarios ya quedaron escritos en «A», sin mandar, y ahora pide permiso. Contestale y mandalos desde ahí.")
        #expect(text(.limit).contains("cuando se libere") && text(nil).contains("llegan dos veces"))
        #expect(text(nil, isThere: false).contains("borralos") && text(.permission, isThere: false) == text(nil, isThere: false))
    }

    // MARK: - A quién

    @Test("Se ofrecen las IA que trabajan en esa carpeta: la abierta primero, y nunca una terminal ni Gemini, que no avisa si pide permiso")
    func recipients() async throws {
        let world = TestWorld(), repo = GitRepo()
        let store = world.makeStore()
        await store.addProject(at: repo.path)
        let project = try #require(store.repoProjects.first)
        #expect(await store.createBranch(.init(projectId: project.id, name: "pagos", isNew: true, mode: .worktree)) == nil)
        let main = try #require(store.repoProjects.first?.branches.first { $0.mode == .main })
        let pagos = try #require(store.repoProjects.first?.branches.first { $0.name == "pagos" })
        for sessionId in pagos.sessions.map(\.id) + main.sessions.map(\.id) { store.archive(sessionId) }
        func add(_ branch: Branch, _ kind: SessionKind) throws -> UUID {
            store.requestNewSession(branchId: branch.id, kind: kind)
            return try #require(store.repoProjects.first?.branches.first { $0.id == branch.id }?.activeSessions.last { $0.kind == kind }?.id)
        }
        let claude = try add(main, .claude), codex = try add(main, .codex)
        _ = try add(main, .shell)
        let gemini = try add(main, .gemini)
        store.activate(gemini)
        #expect(store.runtimes[gemini]?.isRunning == true)
        let other = try add(pagos, .claude)
        store.select(nil)
        #expect(Set(store.diffRecipients(in: repo.path).map(\.id)) == [claude, codex])
        #expect(store.diffRecipients(in: try #require(pagos.worktreePath)).map(\.id) == [other])
        #expect(store.diffRecipients(in: "/no/existe").isEmpty)
        for id in [claude, codex] {
            store.select(.session(id))
            #expect(store.diffRecipients(in: repo.path).first?.id == id)
        }
        store.archive(codex)
        #expect(store.diffRecipients(in: repo.path).map(\.id) == [claude])
    }

    // MARK: - Salir

    @Test("Guardados para después cuentan como algo sin mandar al reiniciar y al salir, salvo que borraras la carpeta")
    func quitting() throws {
        let world = TestWorld()
        let store = world.makeStore()
        let folder = TempDir()
        #expect(store.unsentDiffComments == 0 && !store.isBusyForRestart)
        let review = store.diffReview(for: folder.path)
        #expect(store.diffReview(for: folder.path) === review)
        review.start(path: "a.php", staged: false, lines: lines)
        #expect(store.unsentDiffComments == 0)
        review.note = "Falta validar"
        #expect(store.unsentDiffComments == 1 && store.isBusyForRestart)
        #expect(store.restartSummary() == RestartSummary(unsent: ["el diff de " + (folder.path as NSString).lastPathComponent]))
        var asked: String?
        #expect(HiveAppDelegate.terminateReply(store: store) { asked = $0; return false } == .terminateCancel)
        #expect(asked == "Hay un comentario de un diff sin mandar")
        // El diff no se cuenta dos veces, y el detalle dice cuál es.
        #expect(QuitWarning.detail(store.restartSummary())
            == "Se pierde lo que escribiste sin mandar en «el diff de \((folder.path as NSString).lastPathComponent)».")
        #expect(QuitWarning.message(working: 1, commands: 0, comments: 3) == "Hay una sesión trabajando y 3 comentarios de un diff sin mandar")
        store.diffReview(for: "/no/existe").start(path: "a", staged: false, lines: lines)
        store.diffReview(for: "/no/existe").note = "x"
        #expect(store.unsentDiffComments == 1)
    }

    @Test("Textos de la barra")
    func texts() {
        func comment(_ path: String) -> DiffComment { DiffComment(path: path, staged: false, lines: lines, note: "x") }
        #expect(DiffCommentBar.summary([comment("a")]) == "1 comentario")
        #expect(DiffCommentBar.summary([comment("a"), comment("a")]) == "2 comentarios")
        #expect(DiffCommentBar.summary([comment("a"), comment("b"), comment("a")]) == "3 comentarios en 2 archivos")
        #expect(DiffCommentBar.title(Session(name: "Stock", kind: .codex)) == "Stock (Codex)")
        #expect(DiffCommentBar.title(Session(name: "Claude 2", kind: .claude)) == "Claude 2")
    }
}
