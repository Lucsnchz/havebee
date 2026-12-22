import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// Una hoja en una ventana propia, para escribirle con eventos dirigidos a ella.
@MainActor
private final class SheetWindow {
    let window: NSWindow
    let host: NSHostingView<AnyView>

    init(_ view: some View, defaults: UserDefaults) {
        _ = NSApplication.shared
        host = NSHostingView(rootView: AnyView(view.defaultAppStorage(defaults)))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
    }

    /// El campo del pedido.
    var editor: NSTextView? {
        func find(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, text.accessibilityLabel() == "Pedido" { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        return find(host)
    }

    /// Lo que dice la ayuda en el medio del pedido, como lo pide macOS al mostrarla.
    func promptHelp() -> String? {
        typealias Ask = @convention(c) (AnyObject, Selector, NSPoint, UnsafeMutablePointer<NSRect>) -> Unmanaged<NSString>?
        let selector = NSSelectorFromString("dynamicToolTipStringAtPoint:trackingRect:")
        guard let editor else { return nil }
        let point = editor.convert(NSPoint(x: editor.bounds.midX, y: editor.bounds.midY), to: host)
        for area in host.trackingAreas {
            guard let owner = area.owner as? NSObject, owner.responds(to: selector) else { continue }
            var rect = NSRect.zero
            if let text = unsafeBitCast(owner.method(for: selector), to: Ask.self)(owner, selector, point, &rect) {
                return text.takeUnretainedValue() as String
            }
        }
        return nil
    }

    func key(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// La hoja se cerró.
    func close() {
        host.rootView = AnyView(EmptyView())
        host.layoutSubtreeIfNeeded()
        window.close()
    }
}

@MainActor
@Suite("Vistas: sesión nueva con un pedido")
struct NewSessionViewTests {
    private let world = TestWorld()

    private func check(_ view: some View, size: CGSize, name: String, defaults: UserDefaults, settle: TimeInterval = 0.4) async {
        let reps = await Snapshot.render(view, size: size, name: name, defaults: defaults, settle: settle)
        #expect(reps.count == 2)
        for rep in reps { #expect(Snapshot.distinctColors(rep) > 3, "\(name) parece vacía") }
    }

    private func writeCatalog() throws {
        try """
        {"models": [{"slug": "gpt-6-luna", "display_name": "GPT-6-Luna", "supported_reasoning_levels": [{"effort": "low"}, {"effort": "high"}]}]}
        """.write(to: world.agents.codexHome.appendingPathComponent("models_cache.json"), atomically: true, encoding: .utf8)
    }

    @Test("La hoja: vacía con Claude, y con un pedido, modelo a mano y permisos en Codex")
    func sheet() async throws {
        try writeCatalog()
        world.processes.installed = ["claude", "codex"]
        let store = world.makeStore()
        let repo = GitRepo(name: "tienda")
        await store.addProject(at: repo.path)
        let branch = try #require(store.repoProjects.first?.branches.first)
        let defaults = SnapshotDefaults().defaults
        await check(NewSessionSheet(target: NewSessionTarget(branchId: branch.id, kind: .claude)).environment(store),
                    size: CGSize(width: 500, height: 533), name: "w1-01-nueva-sesion", defaults: defaults)
        let start = SessionStart(prompt: "Agregá validación de stock al checkout.\n\n- Si no alcanza, mostrá cuántas quedan.\n- Sumá los tests.",
                                 model: "gpt-7-prueba", effort: "high", permissions: .readOnly)
        await check(NewSessionSheet(target: NewSessionTarget(branchId: branch.id, kind: .codex, start: start)).environment(store),
                    size: CGSize(width: 500, height: 588), name: "w1-02-nueva-sesion-codex", defaults: defaults)
        let long = SessionStart(prompt: String(repeating: "a ", count: SessionStart.maxPromptBytes))
        await check(NewSessionSheet(target: NewSessionTarget(branchId: branch.id, kind: .claude, start: long)).environment(store),
                    size: CGSize(width: 500, height: 553), name: "w1-03-pedido-muy-largo", defaults: defaults)
    }

    @Test("Nueva rama: el pedido aparece con Claude, Codex y Grok, y no con Gemini ni la terminal")
    func newBranch() async throws {
        let store = world.makeStore()
        let repo = GitRepo(name: "tienda")
        await store.addProject(at: repo.path)
        let project = try #require(store.repoProjects.first)
        for (kind, hasPrompt) in [(SessionKind.claude, true), (.grok, true), (.gemini, false), (.shell, false)] {
            let preferences = SnapshotDefaults()
            preferences.defaults.set(kind.rawValue, forKey: "newBranchFirstSession")
            let sheet = SheetWindow(NewBranchSheet(projectId: project.id).environment(store), defaults: preferences.defaults)
            #expect(await waitUntil { sheet.host.fittingSize.height > 0 })
            #expect((sheet.editor != nil) == hasPrompt, "\(kind.label)")
            sheet.close()
        }
        let preferences = SnapshotDefaults()
        await check(NewBranchSheet(projectId: project.id).environment(store), size: CGSize(width: 500, height: 760),
                    name: "w1-04-nueva-rama-con-pedido", defaults: preferences.defaults, settle: 0.8)
    }

    @Test("La ayuda del cuadro del pedido avisa que no pongas claves, en las dos hojas")
    func promptHelp() async throws {
        let store = world.makeStore()
        let repo = GitRepo(name: "tienda")
        await store.addProject(at: repo.path)
        let project = try #require(store.repoProjects.first)
        let defaults = SnapshotDefaults().defaults
        let sheets = [SheetWindow(NewSessionSheet(target: NewSessionTarget(branchId: project.branches[0].id, kind: .claude)).environment(store), defaults: defaults),
                      SheetWindow(NewBranchSheet(projectId: project.id).environment(store), defaults: defaults)]
        for sheet in sheets {
            #expect(await waitUntil {
                sheet.host.layoutSubtreeIfNeeded()
                return sheet.promptHelp() == "No pongas claves acá: otros programas de esta Mac pueden ver el pedido"
            })
            sheet.close()
        }
    }

    @Test("La sesión que se cerró sin confirmar el pedido lo muestra para copiarlo, con el nombre de su agente")
    func recoveredPrompt() async throws {
        let store = world.makeStore()
        let repo = GitRepo(name: "tienda")
        await store.addProject(at: repo.path)
        let branch = try #require(store.repoProjects.first?.branches.first)
        store.requestNewSession(branchId: branch.id, kind: .grok, start: SessionStart(prompt: "Agregá validación de stock al checkout"))
        let id = try #require(store.branchContext(branch.id)?.branch.sessions.first?.id)
        store.activate(id)
        store.processExited(id, terminal: try #require(store.runtimes[id]?.terminal), code: 1)
        let preferences = SnapshotDefaults()
        preferences.defaults.set("compact", forKey: "layout")
        await check(ContentView().environment(store), size: CGSize(width: 1920, height: 1000), name: "w1-05-pedido-sin-confirmar",
                    defaults: preferences.defaults, settle: 0.8)
    }

    @Test("Si la sesión siguió en otra computadora, el pedido que no salió se ve arriba de dónde está")
    func draftOfAnAwaySession() async throws {
        let store = world.makeStore()
        let repo = GitRepo(name: "tienda")
        await store.addProject(at: repo.path)
        let branch = try #require(store.repoProjects.first?.branches.first)
        for (name, leave) in [("w1-06-borrador-en-otra", { (session: inout Session) in session.elsewhere = "mac-de-casa" }),
                              ("w1-07-borrador-mandada", { $0.sentAway = SentAway(package: UUID(), at: world.now, tree: nil) })] {
            world.processes.installed = []
            store.requestNewSession(branchId: branch.id, kind: .codex, start: SessionStart(prompt: "Agregá validación de stock al checkout"))
            let id = try #require(store.branchContext(branch.id)?.branch.sessions.last?.id)
            store.projects.updateSession(id) {
                leave(&$0)
                $0.keepPromptAsDraft()
            }
            store.runtimes[id]?.status = .dormant
            store.select(.session(id))
            // El fondo de la franja: el de la app, para que el texto se lea también con la terminal en otro tema.
            func band(_ theme: String, _ name: String) async throws -> [NSColor] {
                let preferences = SnapshotDefaults()
                preferences.defaults.set("compact", forKey: "layout")
                preferences.defaults.set(theme, forKey: TerminalPreferences.themeKey)
                let reps = await Snapshot.render(ContentView().environment(store), size: CGSize(width: 1920, height: 1000), name: name,
                                                 defaults: preferences.defaults, settle: 0.8)
                return try reps.map { try #require($0.colorAt(x: 2400, y: 170)) }
            }
            let shown = try await band("system", name)
            for colors in [shown, try await band("dark", name + "-terminal-oscura")] {
                #expect(colors.count == 2 && colors[0].brightnessComponent < 0.4 && colors[1].brightnessComponent > 0.8)
            }
            store.discardRecoveredDraft(id)
            #expect(try await band("system", name + "-descartado") != shown)
        }
    }

    @Test("Segunda opinión: la hoja con el pedido ya escrito, y el ítem solo si la otra IA está instalada")
    func secondOpinion() async throws {
        let store = world.makeStore()
        let repo = GitRepo(name: "tienda")
        await store.addProject(at: repo.path)
        let branch = try #require(store.repoProjects.first?.branches.first)
        let defaults = SnapshotDefaults().defaults
        for (kind, other, name) in [(SessionKind.claude, SessionKind.codex, "w2-01-segunda-opinion-codex"), (.codex, .claude, "w2-02-segunda-opinion-claude")] {
            store.requestNewSession(branchId: branch.id, kind: kind)
            let id = try #require(store.branchContext(branch.id)?.branch.sessions.last?.id)
            func itemHeight() throws -> CGFloat {
                let session = try #require(store.sessionContext(id)?.session)
                return NSHostingView(rootView: VStack { SecondOpinionItems(session: session) }.environment(store)).fittingSize.height
            }
            await AgentAvailability.shared(for: store).refresh().value
            #expect(try itemHeight() == 0) // todavía no hablaron
            store.projects.updateSession(id) { $0.name = "Validación de stock"; $0.lastActivityAt = world.now }
            #expect(try itemHeight() > 0)
            store.openSecondOpinion(on: id, from: other)
            await check(NewSessionSheet(target: try #require(store.newSessionTarget)).environment(store),
                        size: CGSize(width: 500, height: 592), name: name, defaults: defaults)
            world.processes.installed = [try #require(kind.binary)]
            await AgentAvailability.shared(for: store).refresh().value
            #expect(try itemHeight() == 0)
            world.processes.installed = ["claude", "codex"]
        }
    }

    @Test("Con las opciones plegadas se lee lo elegido")
    func summary() {
        #expect(SessionOptionRows.summary(SessionStart(), kind: .claude) == "Como siempre")
        #expect(SessionOptionRows.summary(SessionStart(model: "opus", effort: "xhigh", permissions: .edits), kind: .claude)
            == "opus · esfuerzo muy alto · Editar sin preguntar")
    }

    @Test("Se escribe apenas abre: Enter baja de renglón sin crear nada, Tab no escribe y ⌘↩ crea con el texto tal cual")
    func keyboard() async throws {
        let store = world.makeStore()
        let branch = try #require(store.scratchProject?.branches.first)
        let sheet = SheetWindow(NewSessionSheet(target: NewSessionTarget(branchId: branch.id, kind: .claude)).environment(store),
                                defaults: SnapshotDefaults().defaults)
        #expect(await waitUntil { sheet.editor != nil && sheet.window.firstResponder === sheet.editor })
        let editor = try #require(sheet.editor)
        editor.insertText("Corré \"npm test\" --watch", replacementRange: NSRange(location: NSNotFound, length: 0))
        sheet.window.sendEvent(try sheet.key("\r", code: 0x24))
        editor.insertText("y arreglá lo que falle", replacementRange: NSRange(location: NSNotFound, length: 0))
        let text = "Corré \"npm test\" --watch\ny arreglá lo que falle"
        #expect(editor.string == text)
        sheet.window.sendEvent(try sheet.key("\t", code: 0x30))
        #expect(editor.string == text)
        #expect(sheet.window.performKeyEquivalent(with: try sheet.key("\r", code: 0x24, .command)))
        // Crear espera a que se cierre la hoja.
        #expect(store.scratchProject?.allSessions.isEmpty == true)
        sheet.close()
        #expect(await waitUntil { store.scratchProject?.allSessions.count == 1 })
        #expect(store.scratchProject?.allSessions.first?.start == SessionStart(prompt: text))
        #expect(world.processes.launches.isEmpty)
    }

    @Test("Cancelar no crea nada")
    func cancel() async throws {
        let store = world.makeStore()
        let branch = try #require(store.scratchProject?.branches.first)
        let sheet = SheetWindow(NewSessionSheet(target: NewSessionTarget(branchId: branch.id, kind: .claude, start: SessionStart(prompt: "No"))).environment(store),
                                defaults: SnapshotDefaults().defaults)
        #expect(await waitUntil { sheet.editor?.string == "No" })
        sheet.close()
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(store.scratchProject?.allSessions.isEmpty == true)
    }

    @Test("Esc en la hoja guarda el pedido que esperaba un checkout; si le borraste el texto, lo olvida")
    func escapeWithHeldPrompt() async throws {
        let store = world.makeStore()
        let branch = try #require(store.scratchProject?.branches.first)
        let target = NewSessionTarget(branchId: branch.id, kind: .claude, start: SessionStart(prompt: "No"))
        store.heldSessions = [target]
        for (erase, unsent) in [(false, 1), (true, 0)] {
            let sheet = SheetWindow(NewSessionSheet(target: target).environment(store), defaults: SnapshotDefaults().defaults)
            #expect(await waitUntil { sheet.editor?.string == "No" })
            let editor = try #require(sheet.editor)
            if erase { editor.insertText("", replacementRange: NSRange(location: 0, length: 2)) }
            try await Task.sleep(nanoseconds: 100_000_000)
            #expect(sheet.window.performKeyEquivalent(with: try sheet.key("\u{1b}", code: 0x35)))
            #expect(store.restartSummary().unsent.count == unsent)
            sheet.close()
        }
        #expect(store.scratchProject?.allSessions.isEmpty == true)
    }

    @Test("En «Nueva rama», Enter en el pedido tampoco crea la rama")
    func newBranchReturn() async throws {
        let store = world.makeStore()
        let repo = GitRepo(name: "tienda")
        await store.addProject(at: repo.path)
        let project = try #require(store.repoProjects.first)
        repo.sh("git branch lista")
        let sheet = SheetWindow(NewBranchSheet(projectId: project.id, initialBranch: "lista").environment(store), defaults: SnapshotDefaults().defaults)
        #expect(await waitUntil { sheet.editor != nil })
        let editor = try #require(sheet.editor)
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(sheet.window.makeFirstResponder(editor))
        editor.insertText("Uno", replacementRange: NSRange(location: NSNotFound, length: 0))
        sheet.window.sendEvent(try sheet.key("\r", code: 0x24))
        #expect(editor.string == "Uno\n")
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(store.project(project.id)?.branches.count == 1)
        editor.insertText("Dos", replacementRange: NSRange(location: NSNotFound, length: 0))
        // ⌘↩ la crea desde ahí, con el pedido entero.
        #expect(await waitUntil {
            _ = (try? sheet.key("\r", code: 0x24, .command)).map(sheet.window.performKeyEquivalent)
            return store.project(project.id)?.branches.count == 2
        })
        let branch = try #require(store.project(project.id)?.branches.first { $0.name == "lista" })
        #expect(await waitUntil { store.branchContext(branch.id)?.branch.sessions.first?.start == SessionStart(prompt: "Uno\nDos") })
        sheet.close()
    }
}
