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
        #expect(cut.store.reviews.isEmpty)
        for w in [same, off, cut] { #expect(w.readers.isEmpty) }
        // Le pedís que siga: al terminar se revisa todo, también lo de antes de cortarla.
        try await cut.workUntilReview("dos.js")
        #expect(cut.world.processes.launches.last?.args.last?.contains("- uno.js") == true)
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

    @Test("Quedarse callada no es terminar: no se revisa a medias")
    func quietIsNotDone() async throws {
        let w = try await ReviewWorld()
        try w.ask()
        _ = await w.store.reviewMarks[w.author]?.value
        w.repo.write("uno.js", "x\n")
        w.world.advance(8 * 3600)
        w.tick(30)
        #expect(w.store.runtimes[w.author]?.status == .waiting && w.store.reviews.isEmpty && w.readers.isEmpty)
        // El aviso de que te espera no queda guardado esperando una revisión.
        #expect(w.store.reviewNotices.isEmpty)
        try w.finish()
        #expect(await waitUntil { w.reader != nil })
    }

    @Test("Codex pide permiso mientras corrige: aprobarlo no abre otra revisión")
    func permissionWhileFixing() async throws {
        let w = try await ReviewWorld(.codex)
        try await w.workUntilReview()
        try w.finish(try #require(w.reader).id, two)
        #expect(await waitUntil { w.store.runtimes[w.author]?.status == .working })
        let terminal = try #require(w.store.runtimes[w.author]?.terminal)
        w.tick()
        for state in [AgentSignal.State.working, .blocked, .working] {
            w.store.handle(AgentSignal(app: "codex", state: state), from: terminal, session: w.author)
            w.tick(2)
        }
        #expect(w.review?.phase == .fixing && w.store.reviewMarks.isEmpty)
        w.repo.write("uno.js", "corregido\n")
        try w.finish(nil, "Corregido.")
        w.tick(5)
        #expect(w.review?.result?.ending == .handled && w.readers.count == 1 && w.store.reviewMarks.isEmpty)
    }

    @Test("El primer pedido de Codex, con el que se abre, también se revisa")
    func firstCodexRequest() async throws {
        let w = try await ReviewWorld(.codex)
        let branch = try #require(w.store.project(w.project)?.branches.first)
        let id = try #require(w.store.addSession(to: branch.id, kind: .codex, start: SessionStart(prompt: "Arreglá el buscador"))).id
        await w.store.launch(id)?.value
        #expect(w.store.reviewMarks[id] != nil)
        _ = await w.store.reviewMarks[id]?.value
        try w.ask(id)
        w.repo.write("uno.js", "x\n")
        try w.finish(id)
        #expect(await waitUntil { w.store.reviews[id]?.readerId != nil })
    }

    @Test("Pedirle que siga después de un corte lo escribe Havebee: no es un pedido tuyo")
    func goOn() async throws {
        let w = try await ReviewWorld()
        try w.ask(nil, HavebeeText.goOn)
        #expect(w.store.reviewMarks.isEmpty)
        #expect(w.store.history.load(w.author).map(\.role) == [.system])
    }

    @Test("La pestaña que revisó no se cierra si la estás usando", arguments: ["Enter", "borrador", "nada"])
    func keepsReaderInUse(use: String) async throws {
        let w = try await ReviewWorld(.claude)
        try await w.workUntilReview()
        let reader = try #require(w.reader).id
        let terminal = try #require(w.store.runtimes[reader]?.terminal)
        if use != "nada" { terminal.sendInput(Array("y esto?".utf8)[...]) }
        if use == "Enter" { terminal.sendInput([13]) }
        try w.finish(reader, "HALLAZGOS: 0")
        #expect(w.review?.result?.ending == .clean && w.isClosing(reader) == (use == "nada"))
        guard use == "Enter" else { return }
        // Lo que le preguntaste vos sí avisa.
        try w.ask(reader)
        let posts = w.posts.count
        try w.finish(reader, "Porque falta un caso.")
        #expect(w.posts.count == posts + 1 && w.posts.last?.sessionId == reader)
    }

    @Test("Si la primera se corta mientras corrige, queda para vos; si la que revisa tarda de más, se cierra")
    func ends() async throws {
        let cut = try await ReviewWorld()
        try await cut.workUntilReview()
        try cut.finish(try #require(cut.reader).id, two)
        #expect(await waitUntil { cut.store.runtimes[cut.author]?.status == .working })
        cut.tick()
        cut.store.handle([HiveEvent(sessionId: cut.author, source: "claude", name: "StopFailure", payload: ["error": "authentication_failed"])])
        cut.tick()
        #expect(cut.review?.result == .init(.yours, by: .codex, found: 2))

        let slow = try await ReviewWorld()
        try await slow.workUntilReview()
        let reader = try #require(slow.reader).id
        slow.world.advance(1300)
        slow.tick()
        #expect(slow.review?.result?.ending == .failed && slow.isClosing(reader))
    }

    @Test("Apagarlo corta lo que estaba en marcha, sin perder el aviso de que terminó")
    func turnedOff() async throws {
        let w = try await ReviewWorld()
        try await w.workUntilReview()
        let reader = try #require(w.reader).id
        #expect(w.posts.isEmpty)
        w.store.setReviews(false, project: w.project)
        #expect(w.review == nil && w.isClosing(reader) && w.posts.map(\.body) == ["Listo."])

        let working = try await ReviewWorld()
        try working.ask()
        working.store.setReviews(false, project: working.project)
        working.repo.write("uno.js", "x\n")
        try working.finish()
        working.tick(3)
        #expect(working.readers.isEmpty && working.store.reviews.isEmpty && working.posts.map(\.body) == ["Listo."])
    }
}
