import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
@Suite("Comentarios del diff: la hoja", .serialized)
struct DiffCommentSheetTests {
    /// Dos archivos cambiados en la carpeta principal, y una sesión de Claude y una de Codex ahí.
    @MainActor
    final class Fixture {
        let world = TestWorld()
        let repo = GitRepo(name: "ecommerce")
        let store: AppStore
        let target: DiffTarget
        let claude: UUID
        let codex: UUID
        var review: DiffReview { store.diffReview(for: repo.path) }

        init() async throws {
            func order(_ total: String, _ rows: String) -> String {
                """
                <?php

                class Order extends Model
                {
                    public function total(): int
                    {
                        \(total)
                    }

                    public function items()
                    {
                        return $this->hasMany(Item::class);
                    }

                    public function discount(): int
                    {
                \(rows)
                    }
                }

                """
            }
            repo.write("app/Order.php", order("return $this->subtotal;", "        return 0;"))
            repo.write("routes/web.php", "<?php\n\nRoute::get('/', Home::class);\n")
            repo.commit("Pedidos")
            repo.write("app/Order.php", order("$tax = $this->subtotal * 0.21;\n\n        return $this->subtotal + $tax;",
                                             "        $coupon = $this->coupon;\n        return $coupon ? $coupon->amount : 0;"))
            repo.write("routes/web.php", "<?php\n\nRoute::get('/', Home::class);\nRoute::post('/checkout', Checkout::class);\n")
            store = world.makeStore()
            await store.addProject(at: repo.path)
            await store.refreshGitNow()
            let project = try #require(store.repoProjects.first)
            let branch = try #require(project.branches.first)
            store.requestNewSession(branchId: branch.id, kind: .claude)
            store.requestNewSession(branchId: branch.id, kind: .codex)
            let sessions = try #require(store.project(project.id)?.branches.first?.activeSessions)
            claude = try #require(sessions.last { $0.kind == .claude }?.id)
            codex = try #require(sessions.last { $0.kind == .codex }?.id)
            store.projects.updateSession(claude) { $0.name = "Impuestos del pedido" }
            store.projects.updateSession(codex) { $0.name = "Checkout" }
            store.select(.session(claude))
            let status = try #require(store.dirStatus[repo.path])
            let change = try #require(status.changes.first { $0.path == "app/Order.php" })
            target = DiffTarget.make(directory: repo.path, status: status, change: change, staged: false)
        }

        /// Las líneas del diff de un archivo, como las ve la hoja.
        func diff(_ path: String) throws -> FileDiff {
            let file = try #require(target.files.first { $0.change.path == path })
            return repo.git.diff(for: file.change, staged: file.staged, in: repo.path)
        }

        func comment(_ path: String, _ from: Int, _ to: Int, _ note: String) throws {
            review.start(path: path, staged: false, lines: try diff(path).lines(from: from, to: to))
            review.note = note
            review.saveDraft()
        }

        /// Deja una sesión corriendo y lista para recibir un pegado, y anota lo que se le escribe.
        /// `speaks`: ya avisó que arrancó.
        func run(_ id: UUID, speaks: Bool = true) async throws -> () -> [UInt8] {
            store.activate(id)
            let terminal = try #require(store.runtimes[id]?.terminal)
            var sent: [UInt8] = []
            let original = terminal.onUserInput
            terminal.onUserInput = { data in
                sent += data
                original?(data)
            }
            terminal.feed(text: "\u{1B}[?2004h")
            #expect(await waitUntil { terminal.terminalStateSnapshot().bracketedPasteMode })
            if speaks, id == claude {
                store.handle([HiveEvent(sessionId: id, source: "claude", name: "SessionStart", payload: ["source": "startup"])])
            } else if speaks {
                store.handle(AgentSignal(app: "codex", state: .idle), from: terminal, session: id)
            }
            return { sent }
        }
    }

    @Test("Capturas: la pista, escribiendo, varios comentarios, la pregunta al cerrar y un permiso")
    func screens() async throws {
        let f = try await Fixture()
        let defaults = SnapshotDefaults()
        func check(_ name: String, size: CGSize = CGSize(width: 1060, height: 680), target: DiffTarget? = nil) async {
            let images = await Snapshot.render(DiffSheet(target: target ?? f.target).environment(f.store), size: size, name: name,
                                               defaults: defaults.defaults, settle: 0.6)
            #expect(images.count == 2)
        }
        await check("comentar-01-pista")
        _ = try await f.run(f.claude)
        _ = try await f.run(f.codex)
        let lines = try f.diff("app/Order.php").lines
        f.review.start(path: "app/Order.php", staged: false, lines: try f.diff("app/Order.php").lines(from: 5, to: 7))
        await check("comentar-02-escribiendo")
        f.review.note = "El 0.21 tiene que salir de la configuración de la tienda,\nno estar escrito acá."
        f.review.saveDraft()
        try f.comment("app/Order.php", lines.count - 5, lines.count - 5, "¿Y si el cupón está vencido?")
        try f.comment("routes/web.php", 4, 4, "Falta el middleware de sesión")
        await check("comentar-03-varios")
        await check("comentar-04-1920", size: CGSize(width: 1840, height: 1000))
        await check("comentar-05-minimo", size: CGSize(width: 800, height: 500))
        f.store.runtimes[f.claude]?.status = .attention
        await check("comentar-06-permiso", size: CGSize(width: 800, height: 500))
    }

    // MARK: - Con el mouse y el teclado

    /// La hoja en una ventana propia. Las líneas miden 17 puntos y la 1 del diff arranca a los 73.
    func open(_ f: Fixture) async -> OffscreenMouse {
        let view = DiffSheet(target: f.target).environment(f.store).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark)
        let mouse = await OffscreenMouse(view, size: CGSize(width: 1060, height: 680))
        mouse.window.appearance = NSAppearance(named: .darkAqua)
        try? await Task.sleep(for: .milliseconds(300))
        return mouse
    }

    /// El número de una línea, mientras no haya un comentario arriba.
    func gutter(_ line: Int) -> CGPoint { CGPoint(x: 350, y: 73 + 17 * (Double(line) - 0.5)) }

    @Test("Un clic en el número elige esa línea, y arrastrar, un rango para cualquier lado sin salir de su parte")
    func picking() async throws {
        let f = try await Fixture()
        let mouse = await open(f)
        // El texto no: ahí se selecciona para copiar.
        try await mouse.click(CGPoint(x: 600, y: gutter(5).y))
        #expect(f.review.draft == nil)
        try await mouse.click(gutter(5))
        #expect(f.review.draft?.lines.map(\.id) == [5] && f.review.draft?.path == "app/Order.php")
        // Con ⇧ se estira el mismo.
        try await mouse.click(gutter(3), modifiers: .shift)
        #expect(f.review.draft?.lines.map(\.id) == [3, 4, 5])
        f.review.cancelDraft()
        try await Task.sleep(for: .milliseconds(120))
        try await mouse.drag([gutter(5), gutter(6), gutter(7)])
        #expect(f.review.draft?.lines.map(\.id) == [5, 6, 7])
        f.review.cancelDraft()
        try await Task.sleep(for: .milliseconds(120))
        try await mouse.drag([gutter(7), gutter(6), gutter(4)])
        #expect(f.review.draft?.lines.map(\.id) == [4, 5, 6, 7])
        f.review.cancelDraft()
        try await Task.sleep(for: .milliseconds(120))
        try await mouse.drag([gutter(8), CGPoint(x: 350, y: 300), CGPoint(x: 350, y: 380)])
        #expect(f.review.draft?.lines.map(\.id) == [8, 9, 10])
    }

    @Test("Escribir, sumar con ⌘↩, comentar otro archivo y mandar todo junto a la sesión abierta")
    func wholeFlow() async throws {
        let f = try await Fixture()
        let sent = try await f.run(f.claude)
        let mouse = await open(f)
        try await mouse.drag([gutter(5), gutter(6), gutter(7)])
        let editor = try #require(mouse.window.firstResponder as? NSTextView, "el campo toma el teclado")
        editor.insertText("Sacalo de la configuración", replacementRange: editor.selectedRange())
        try await mouse.press("\r", code: 0x24)
        editor.insertText("y agregá un test", replacementRange: editor.selectedRange())
        #expect(f.review.note == "Sacalo de la configuración\ny agregá un test", "Enter baja de línea")
        // Las flechas son del campo: no cambian de archivo.
        try await mouse.press("\u{F701}", code: 0x7D, [.function, .numericPad])
        #expect(f.review.draft != nil)
        mouse.capture("comentar-07-escrito")
        #expect(try await mouse.press("\r", code: 0x24, .command))
        #expect(f.review.draft == nil && f.review.comments.map(\.note) == ["Sacalo de la configuración\ny agregá un test"])
        #expect(sent().isEmpty, "⌘↩ en el campo suma, no manda")

        // Ahora sí, la flecha pasa al otro archivo.
        #expect(try await mouse.press("\u{F701}", code: 0x7D, [.function, .numericPad]))
        try await Task.sleep(for: .milliseconds(400))
        try await mouse.click(gutter(4))
        #expect(f.review.draft?.path == "routes/web.php" && f.review.draft?.lines.map(\.text) == ["Route::post('/checkout', Checkout::class);"])
        f.review.note = "Falta el middleware"
        f.review.saveDraft()
        try await Task.sleep(for: .milliseconds(120))
        let text = DiffCommentMessage.text(f.review.comments)
        #expect(try await mouse.press("\r", code: 0x24, .command))
        #expect(await waitUntil { f.review.comments.isEmpty })
        #expect(sent() == ReplySender.pasteStart + Array(text.utf8) + ReplySender.pasteEnd + [13])
        #expect(f.store.undoAction?.message == "Le mandé 2 comentarios a «Impuestos del pedido»")
        #expect(f.store.runtimes[f.claude]?.status == .working)
    }

    @Test("Con un permiso pendiente ⌘↩ no manda nada, y los comentarios siguen ahí")
    func permission() async throws {
        let f = try await Fixture()
        let sent = try await f.run(f.claude)
        try f.comment("app/Order.php", 5, 5, "Sacalo de la configuración")
        f.store.runtimes[f.claude]?.status = .attention
        let mouse = await open(f)
        try await mouse.press("\r", code: 0x24, .command)
        try await Task.sleep(for: .milliseconds(500))
        #expect(sent().isEmpty && f.review.comments.count == 1)
        #expect(f.store.runtimes[f.claude]?.status == .attention)
        // Cuando le contestás, el botón vuelve solo.
        f.store.runtimes[f.claude]?.status = .waiting
        try await Task.sleep(for: .milliseconds(150))
        #expect(try await mouse.press("\r", code: 0x24, .command))
        #expect(await waitUntil { sent().last == 13 && f.review.comments.isEmpty })
    }

    @Test("Recién abierta no se le escribe; si pasa un rato y no avisa que arrancó, lo decidís vos")
    func notReady() async throws {
        let f = try await Fixture()
        let sent = try await f.run(f.claude, speaks: false)
        try f.comment("app/Order.php", 5, 5, "Sacalo de la configuración")
        let mouse = await open(f)
        #expect(try await mouse.press("\r", code: 0x24, .command))
        try await Task.sleep(for: .milliseconds(200))
        mouse.capture("comentar-15-arrancando")
        f.world.advance(ReplySender.startupTime)
        #expect(try await mouse.press("\r", code: 0x24, .command))
        try await Task.sleep(for: .milliseconds(200))
        mouse.capture("comentar-16-no-avisa")
        #expect(sent().isEmpty && f.review.comments.count == 1)
        // «Mandar igual»
        try await mouse.click(CGPoint(x: 1000, y: 625))
        #expect(await waitUntil { f.review.comments.isEmpty })
        #expect(sent().last == 13)
    }

    @Test("Si pide permiso justo antes del Enter, dice que ya quedaron escritos ahí, también al volver a abrir la hoja")
    func writtenButNotSent() async throws {
        let f = try await Fixture()
        let sent = try await f.run(f.claude)
        try f.comment("app/Order.php", 5, 5, "Sacalo de la configuración")
        do {
            let mouse = await open(f)
            #expect(try await mouse.press("\r", code: 0x24, .command))
            #expect(await waitUntil { !sent().isEmpty })
            f.store.runtimes[f.claude]?.status = .attention
            #expect(await waitUntil { f.review.written != nil })
            #expect(!sent().contains(13) && f.review.comments.count == 1)
            try await Task.sleep(for: .milliseconds(150))
            mouse.capture("comentar-12-escritos")
        }
        // Le contestás el permiso y volvés: sigue escrito, y mandarlo de nuevo lo haría llegar dos veces.
        f.store.runtimes[f.claude]?.status = .waiting
        let mouse = await open(f)
        #expect(f.review.written?.session == f.claude && f.store.runtimes[f.claude]?.draft.hasText == true)
        mouse.capture("comentar-13-escritos-al-volver")
        // Lo mandaste desde la sesión: queda sacarlo de acá.
        f.store.runtimes[f.claude]?.terminal?.sendInput([13])
        #expect(f.store.runtimes[f.claude]?.draft.hasText == false && f.review.comments.count == 1)
        try await Task.sleep(for: .milliseconds(150))
        mouse.capture("comentar-14-ya-mandados")
        try await mouse.click(CGPoint(x: 1000, y: 625))
        #expect(f.review.comments.isEmpty && f.review.written == nil)
    }

    @Test("Va a la sesión que se ve elegida, aunque otra pase a ser la primera de la lista")
    func keepsRecipient() async throws {
        let f = try await Fixture()
        let toClaude = try await f.run(f.claude), toCodex = try await f.run(f.codex)
        try f.comment("app/Order.php", 5, 5, "Sacalo de la configuración")
        #expect(f.store.diffRecipients(in: f.repo.path).first?.id == f.claude)
        let mouse = await open(f)
        f.store.select(.session(f.codex))
        #expect(f.store.diffRecipients(in: f.repo.path).first?.id == f.codex)
        try await Task.sleep(for: .milliseconds(150))
        #expect(try await mouse.press("\r", code: 0x24, .command))
        #expect(await waitUntil { f.review.comments.isEmpty })
        #expect(toClaude().last == 13 && toCodex().isEmpty)
    }

    @Test("⌘↩ manda a la que elegís en «Para», también si la cambiás dos veces")
    func sendsToChosen() async throws {
        let f = try await Fixture()
        let toClaude = try await f.run(f.claude), toCodex = try await f.run(f.codex)
        try f.comment("app/Order.php", 5, 5, "Sacalo de la configuración")
        let mouse = await open(f)
        // Lo mismo que hace el selector.
        for id in [f.codex, f.claude, f.codex] {
            f.review.recipient = id
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(try await mouse.press("\r", code: 0x24, .command))
        #expect(await waitUntil { f.review.comments.isEmpty })
        #expect(toCodex().last == 13 && toClaude().isEmpty)
        #expect(f.store.undoAction?.message == "Le mandé el comentario a «Checkout»")
    }

    @Test("Si la elegida se va a otra carpeta no se cambia por otra: hay que volver a elegir")
    func recipientLeaves() async throws {
        let f = try await Fixture()
        let project = try #require(f.store.repoProjects.first)
        #expect(await f.store.createBranch(.init(projectId: project.id, name: "otra", isNew: true, mode: .worktree)) == nil)
        let worktree = try #require(f.store.project(project.id)?.branches.first { $0.name == "otra" }?.worktreePath)
        f.store.select(.session(f.claude))
        let toClaude = try await f.run(f.claude), toCodex = try await f.run(f.codex)
        try f.comment("app/Order.php", 5, 5, "Sacalo de la configuración")
        let mouse = await open(f)
        #expect(f.review.recipient == f.claude)
        f.store.handle([HiveEvent(sessionId: f.claude, source: "claude", name: "PostToolUse", payload: ["tool_name": "Bash", "cwd": .string(worktree)],
                                  launchId: f.store.runtimes[f.claude]?.launchId)])
        #expect(f.store.diffRecipients(in: f.repo.path).map(\.id) == [f.codex])
        try await Task.sleep(for: .milliseconds(200))
        mouse.capture("comentar-11-se-fue")
        try await mouse.press("\r", code: 0x24, .command)
        try await Task.sleep(for: .milliseconds(600))
        #expect(toClaude().isEmpty && toCodex().isEmpty && f.review.comments.count == 1)
        f.review.recipient = f.codex
        try await Task.sleep(for: .milliseconds(150))
        #expect(try await mouse.press("\r", code: 0x24, .command))
        #expect(await waitUntil { f.review.comments.isEmpty })
        #expect(toClaude().isEmpty && toCodex().last == 13)
    }

    @Test("Esc cierra un comentario vacío; con algo escrito, pregunta antes de cerrar la hoja")
    func closing() async throws {
        let f = try await Fixture()
        let mouse = await open(f)
        try await mouse.click(gutter(5))
        #expect(f.review.draft != nil)
        try await mouse.press("\u{1B}", code: 0x35)
        #expect(f.review.draft == nil)
        try await mouse.click(gutter(5))
        f.review.note = "Sacalo de la configuración"
        try await mouse.press("\u{1B}", code: 0x35)
        #expect(f.review.all.count == 1, "no se pierde")
        mouse.capture("comentar-08-cerrar")
        // «Descartarlo», en la barra que apareció.
        try await mouse.click(CGPoint(x: 706, y: 658))
        #expect(f.review.all.isEmpty)
    }

    @Test("Si el archivo cambia mientras comentás, el comentario queda con lo que viste")
    func outdated() async throws {
        let f = try await Fixture()
        try f.comment("app/Order.php", 5, 7, "Sacalo de la configuración")
        try f.comment("routes/web.php", 4, 4, "Falta el middleware")
        f.repo.write("app/Order.php", "<?php\n\nclass Order extends Model\n{\n}\n")
        let mouse = await open(f)
        #expect(f.review.comments[0].place == "líneas 7 a 9" && f.review.comments[0].lines.count == 3)
        #expect(DiffComment.anchor(of: f.review.comments[0].lines, in: try f.diff("app/Order.php").lines) == nil)
        mouse.capture("comentar-09-cambio")
        // Se vuelve al archivo como estaba en el último commit: sin diferencias, y el comentario sigue.
        #expect(f.repo.sh("git checkout -q app/Order.php").ok)
        try await mouse.press("\u{F701}", code: 0x7D, [.function, .numericPad])
        try await mouse.press("\u{F700}", code: 0x7E, [.function, .numericPad])
        try await Task.sleep(for: .milliseconds(400))
        mouse.capture("comentar-10-sin-diferencias")
        #expect(f.review.comments.count == 2)
    }
}
