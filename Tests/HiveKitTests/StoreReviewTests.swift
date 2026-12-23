import Foundation
@testable import HiveCore
import Testing
@testable import HiveKit

/// Un repo de verdad y dos agentes de mentira: uno trabaja y el otro lo revisa.
@MainActor
final class ReviewWorld {
    let world = TestWorld()
    let repo = GitRepo(name: "tienda")
    let store: AppStore
    let project: UUID
    let author: UUID

    init(_ kind: SessionKind = .claude, on: Bool = true) async throws {
        store = world.makeStore()
        await store.addProject(at: repo.path)
        project = try #require(store.repoProjects.first?.id)
        store.setReviews(on, project: project)
        let branch = try #require(store.project(project)?.branches.first)
        author = try #require(store.addSession(to: branch.id, kind: kind, start: nil)).id
        await store.launch(author)?.value
        try await ready(author)
    }

    /// Ya puede recibir un pegado.
    func ready(_ id: UUID) async throws {
        let terminal = try #require(store.runtimes[id]?.terminal)
        terminal.feed(text: "\u{1B}[?2004h")
        #expect(await waitUntil { terminal.terminalStateSnapshot().bracketedPasteMode })
    }

    var review: Review? { store.reviews[author] }
    var reader: Session? { review?.readerId.flatMap { store.sessionContext($0) }?.session }
    var readers: [Session] { store.project(project)?.allSessions.filter { $0.start?.isReview == true } ?? [] }
    var posts: [FakeNotifier.Post] { world.notifier.posts }

    func tick(_ seconds: Int = 1) {
        for _ in 0..<seconds {
            world.advance(1)
            store.tick()
        }
    }

    func ask(_ id: UUID? = nil, _ prompt: String = "Arreglá el buscador") throws {
        let id = id ?? author, rt = try #require(store.runtimes[id])
        if rt.kind == .codex {
            store.handle(AgentSignal(app: "codex", state: .working), from: try #require(rt.terminal), session: id)
        } else {
            store.handle([HiveEvent(sessionId: id, source: rt.kind.rawValue, name: "UserPromptSubmit", payload: ["prompt": .string(prompt)])])
        }
        tick()
    }

    func finish(_ id: UUID? = nil, _ answer: String = "Listo.") throws {
        let id = id ?? author, rt = try #require(store.runtimes[id])
        if rt.kind == .codex {
            store.handle(AgentSignal(app: "codex", state: .done), from: try #require(rt.terminal), session: id)
            store.handle([HiveEvent(sessionId: id, source: "codex", name: "", payload: [
                "type": "agent-turn-complete", "thread-id": .string("t-\(id)"), "last-assistant-message": .string(answer)])])
        } else {
            store.handle([HiveEvent(sessionId: id, source: rt.kind.rawValue, name: "Stop", payload: ["last_assistant_message": .string(answer)])])
        }
        tick()
    }

    /// Un pedido que cambia un archivo, hasta que la otra se abre a revisarlo.
    func workUntilReview(_ file: String = "uno.js", answer: String = "Listo.") async throws {
        try ask()
        _ = await store.reviewMarks[author]?.value
        repo.write(file, "x\n")
        try finish(nil, answer)
        #expect(await waitUntil { reader.flatMap { store.runtimes[$0.id]?.terminal } != nil })
        try ask(try #require(reader).id, reader?.start?.prompt ?? "")
    }

    /// Se la cerró. Los procesos son de mentira: no terminan solos.
    func isClosing(_ id: UUID) -> Bool { store.runtimes[id].map { !$0.isRunning || $0.isStopping || $0.status.isStopping } ?? true }
}

@MainActor
@Suite("Store: revisión entre IAs")
struct StoreReviewTests {
    private let two = "1. uno.js:1 falla\n2. uno.js:2 falla\nHALLAZGOS: 2"

    @Test("Revisa solo lo que cambió, sin poder escribir, y una sola vuelta con un solo aviso")
    func oneRound() async throws {
        let w = try await ReviewWorld()
        w.repo.write("mio.js", "de antes\n")
        let selection = w.store.selection
        try await w.workUntilReview()
        let reader = try #require(w.reader)
        #expect(reader.kind == .codex && reader.start?.secondOpinionOf == w.author && reader.name == "Revisión: Arreglá el buscador")
        let launch = try #require(w.world.processes.launches.last)
        #expect(launch.args.contains("read-only") && launch.args.last?.contains("- uno.js") == true && launch.args.last?.contains("mio.js") == false)
        #expect(w.store.selection == selection && w.posts.isEmpty && w.store.isBusyForRestart)

        try w.finish(reader.id, two)
        #expect(w.review?.phase == .fixing)
        #expect(await waitUntil { w.store.runtimes[w.author]?.status == .working })
        w.tick()
        w.store.handle([HiveEvent(sessionId: w.author, source: "claude", name: "UserPromptSubmit", payload: ["prompt": "[Havebee] Codex revisó"])])
        w.repo.write("uno.js", "corregido\n")
        try w.finish(nil, "Corregí las dos.")
        w.tick(5)
        #expect(w.review?.result == .init(.handled, by: .codex, found: 2))
        #expect(w.readers.count == 1 && w.store.reviewMarks.isEmpty)
        #expect(w.posts.map(\.body) == ["Codex encontró 2 cosas, ya atendidas\nCorregí las dos."])
        #expect(w.isClosing(reader.id) && w.store.runtimes[reader.id]?.unseen == false)
        // Lo que escribió Havebee no figura como tuyo.
        #expect(w.store.history.load(w.author).filter { $0.role == .user }.map(\.text) == ["Arreglá el buscador"])

        // Tu próximo pedido se revisa de nuevo, y queda una sola pestaña de revisión.
        try await w.workUntilReview("dos.js")
        #expect(w.readers.count == 2 && w.readers.filter { !$0.isArchived }.map(\.id) == [w.reader?.id])
        try w.finish(try #require(w.reader).id, "HALLAZGOS: 0")
        #expect(w.review?.result == .init(.clean, by: .codex))
        #expect(w.posts.last?.body == "Codex revisó y no encontró nada\nListo.")
    }

    @Test("Codex trabaja y Claude revisa, también una sola vuelta")
    func codexIsReviewed() async throws {
        let w = try await ReviewWorld(.codex)
        try await w.workUntilReview()
        #expect(w.reader?.kind == .claude)
        try w.finish(try #require(w.reader).id, two)
        #expect(await waitUntil { w.store.runtimes[w.author]?.status == .working })
        w.tick()
        w.repo.write("uno.js", "corregido\n")
        try w.finish(nil, "Corregido.")
        w.tick(5)
        #expect(w.review?.result == .init(.handled, by: .claude, found: 2) && w.readers.count == 1 && w.store.reviewMarks.isEmpty)
    }

    @Test("Si te preguntó algo avisa enseguida, no se le manda nada y decidís vos")
    func question() async throws {
        let w = try await ReviewWorld()
        try await w.workUntilReview(answer: "Hice la mitad. ¿Sigo con la otra?")
        #expect(w.posts.map(\.sessionId) == [w.author])
        let reader = try #require(w.reader).id
        try w.finish(reader, two)
        #expect(w.review?.result == .init(.yours, by: .codex, found: 2))
        #expect(w.store.runtimes[w.author]?.status == .waiting && w.store.runtimes[reader]?.isRunning == true)
        w.tick(5)
        #expect(w.posts.count == 1)
        w.store.sendReview(w.author)
        #expect(await waitUntil { w.store.runtimes[w.author]?.status == .working })
    }

    @Test("Sin cambios, apagado, cortado por vos o en una segunda opinión no se abre nada")
    func notReviewed() async throws {
        let same = try await ReviewWorld()
        try same.ask()
        try same.finish()
        #expect(await waitUntil { same.store.reviews.isEmpty && !same.posts.isEmpty })
        #expect(same.posts.map(\.body) == ["Listo."])

        let off = try await ReviewWorld(on: false)
        try off.ask()
        off.repo.write("uno.js", "x\n")
        try off.finish()
        #expect(off.posts.map(\.body) == ["Listo."] && off.store.reviewMarks.isEmpty)

        let cut = try await ReviewWorld()
        try cut.ask()
        _ = await cut.store.reviewMarks[cut.author]?.value
        cut.repo.write("uno.js", "x\n")
        cut.store.runtimes[cut.author]?.terminal?.sendInput([0x1B])
        cut.tick(3)
        #expect(cut.store.reviews.isEmpty && cut.store.reviewMarks.isEmpty)
        for w in [same, off, cut] { #expect(w.readers.isEmpty) }
    }

    @Test("Le pedís otra cosa mientras la revisan: no se le manda nada y al final se revisa todo junto")
    func newRequest() async throws {
        let w = try await ReviewWorld()
        try await w.workUntilReview()
        let first = try #require(w.reader).id
        try w.ask(nil, "Y ahora el carrito")
        #expect(w.review == nil && w.isClosing(first))
        try await w.workUntilReview("dos.js")
        let prompt = try #require(w.reader?.id == first ? nil : w.world.processes.launches.last?.args.last)
        #expect(prompt.contains("- dos.js") && prompt.contains("- uno.js"))
    }

    @Test("En el trabajo de noche la tarea termina cuando terminan de revisarla, y queda anotado")
    func overnight() async throws {
        let w = try await ReviewWorld()
        w.store.night.errands = [Errand(projectId: w.project, kind: .claude, start: SessionStart(prompt: "Hacé los tests", permissions: .auto))]
        w.store.beginNight()
        #expect(await waitUntil { w.tick(); return w.store.night.errands[0].sessionId != nil })
        let id = try #require(w.store.night.errands[0].sessionId)
        #expect(await waitUntil { w.store.runtimes[id]?.terminal != nil })
        try w.ask(id, "Hacé los tests")
        _ = await w.store.reviewMarks[id]?.value
        let folder = try #require(w.store.errandBranch(w.store.night.errands[0])?.worktreePath)
        try "x\n".write(toFile: folder + "/t.js", atomically: true, encoding: .utf8)
        try w.finish(id)
        #expect(await waitUntil { w.tick(); return w.store.reviews[id]?.readerId.flatMap { w.store.runtimes[$0]?.terminal } != nil })
        #expect(w.store.night.errands[0].phase == .working)
        let reader = try #require(w.store.reviews[id]?.readerId)
        try w.ask(reader, "revisá")
        // De noche no hay nadie para contestarle.
        w.store.runtimes[reader]?.status = .attention
        w.tick(3)
        #expect(w.store.night.errands[0].phase == .done && w.store.night.errands[0].review?.ending == .failed)
        #expect(w.posts.allSatisfy { $0.sessionId != id && $0.sessionId != reader })
    }
}
