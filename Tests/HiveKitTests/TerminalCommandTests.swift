import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// Un proyecto con sesiones de Terminal, donde el test dice qué corre en primer plano en cada una.
@MainActor
private final class Terminals {
    let world = TestWorld()
    let folder = TempDir("hive-terminales")
    let store: AppStore
    var running: [ObjectIdentifier: ForegroundCommand] = [:]
    /// Cómo termina lo que corra desde ahora.
    var ending: ProcessEnding? = .code(0)
    let ids: [UUID]

    init(_ sessions: [Session] = [Session(name: "Terminal 1", kind: .shell)]) throws {
        ids = sessions.map(\.id)
        let branch = Branch(name: "main", mode: .main, sessions: sessions)
        let project = Project(name: "ecommerce", path: folder.path, branches: [branch])
        try StateStore(file: world.paths.stateFile).save(HiveState(projects: [project], expanded: [project.id, branch.id]))
        var environment = world.environment
        let table = Table()
        environment.foregroundCommand = { table.owner?.running[ObjectIdentifier($0)] }
        environment.watchExit = { _ in { table.owner?.ending } }
        store = AppStore(environment: environment)
        table.owner = self
        for id in ids { store.launch(id) }
    }

    private final class Table { weak var owner: Terminals? }

    func rt(_ index: Int = 0) throws -> SessionRuntime { try #require(store.runtimes[ids[index]]) }

    /// Lo que corre desde ahora en esa terminal; nil, el shell esperando.
    func run(_ label: String?, group: pid_t = 100, in index: Int = 0) throws {
        let terminal = try #require(try rt(index).terminal)
        running[ObjectIdentifier(terminal)] = label.map { ForegroundCommand(group: group, label: $0) }
    }

    /// Pasan los segundos, con una mirada en cada uno.
    func pass(_ seconds: Int) {
        for _ in 0..<seconds {
            world.advance(1)
            store.tick()
        }
    }

    /// Corre ese tiempo y vuelve al shell.
    func finish(_ label: String?, group: pid_t = 100, after seconds: Int, in index: Int = 0) throws {
        try run(label, group: group, in: index)
        pass(seconds)
        try run(nil, in: index)
        pass(3)
    }

    func title(_ index: Int = 0) throws -> String {
        let session = try #require(store.sessionContext(ids[index])?.session)
        return SessionTitle.shown(session, running: try rt(index).runningCommand)
    }
}

@MainActor
@Suite("Terminal: la pestaña dice qué está corriendo", .serialized)
struct TerminalCommandTests {
    @Test("Aparece si sigue corriendo a la segunda mirada, y se va al volver al shell")
    func title() throws {
        let t = try Terminals()
        try t.run("ls")
        t.store.tick()
        #expect(try t.title() == "Terminal 1")
        try t.run(nil)
        t.store.tick()
        try t.run("npm run build", group: 101)
        t.store.tick()
        t.store.tick()
        #expect(try t.title() == "npm run build")
        // El que sigue en la misma línea (`npm run build && npm run dev`) no la hace pasar por «Terminal 1».
        try t.run("npm run dev", group: 102)
        t.store.tick()
        #expect(try t.title() == "npm run build")
        t.store.tick()
        #expect(try t.title() == "npm run dev")
        try t.run(nil)
        t.store.tick()
        #expect(try t.title() == "Terminal 1")
    }

    @Test("Un nombre puesto a mano gana")
    func renamed() throws {
        let t = try Terminals()
        try t.run("npm run dev")
        t.store.tick()
        t.store.tick()
        t.store.beginRename(.session(t.ids[0]))
        #expect(t.store.renameText == "Terminal 1", "se renombra la sesión, no el comando")
        t.store.renameText = "Servidor"
        t.store.commitRename(try #require(t.store.rename))
        #expect(try t.title() == "Servidor")
        #expect(try t.rt().runningCommand == "npm run dev")
    }

    @Test("Con zsh y un proceso de verdad; no queda escrito en el estado guardado")
    func realShell() async throws {
        let world = TestWorld()
        var real = world.environment
        real.processes = TerminalProcessStarter()
        let store = AppStore(environment: real)
        let branch = try #require(store.scratchProject?.branches.first)
        store.requestNewSession(branchId: branch.id, kind: .shell)
        let id = try #require(store.scratchProject?.branches.first?.sessions.last).id
        store.activate(id)
        let rt = try #require(store.runtimes[id])
        let terminal = try #require(rt.terminal)
        defer { terminal.hangUp(grace: 0.4) }
        #expect(await waitUntil { terminal.isProcessRunning })
        store.tick()
        #expect(rt.runningCommand == nil)
        // Un script con su intérprete, en una carpeta con espacios como la de Herd, un argumento suelto y una clave.
        let folder = world.home.appendingPathComponent("Library/Application Support/Herd")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("servidor.sh")
        try "#!/bin/sh\nsleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        terminal.sendInput(Array("CLAVE=hunter2 '\(script.path)' local --token hunter2\r".utf8)[...])
        #expect(await waitUntil { store.tick(); return rt.runningCommand == "servidor.sh local" })
        // Lo que se cortaría se dice igual que en la pestaña, no con el nombre del proceso («sh»).
        #expect(terminal.foregroundJob != "servidor.sh local")
        store.requestStop(id)
        let alert = try #require(store.alert)
        #expect(alert.title == "«servidor.sh local» está corriendo en «Terminal 1»")
        #expect(alert.message.contains("Para cortar solo «servidor.sh local» y seguir en la terminal, apretá Ctrl+C."))
        store.alert = nil
        store.requestRemoval(.session(id))
        #expect(store.pendingRemoval?.message.hasPrefix("«servidor.sh local» está corriendo: se corta.") == true)
        store.pendingRemoval = nil
        #expect(store.restartSummary() == RestartSummary(lost: ["servidor.sh local"]))
        store.saveNow()
        let saved = try String(contentsOf: world.paths.stateFile, encoding: .utf8)
        #expect(!saved.contains("servidor.sh") && !saved.contains("hunter2"))
        terminal.sendInput([3])
        #expect(await waitUntil { store.tick(); return rt.runningCommand == nil })
        #expect(store.interruptConfirmation(.stop, of: id) == nil && store.restartSummary() == RestartSummary())
        // Como oh-my-zsh: el título es la línea entera.
        terminal.sendInput(Array("preexec() { print -n \"\\e]2;$1\\a\" }\r".utf8)[...])
        terminal.sendInput(Array("(CLAVE=hunter2; sleep 30; true)\r".utf8)[...])
        #expect(await waitUntil { store.tick(); return rt.foreground != nil && rt.title.contains("hunter2") })
        let session = try #require(store.sessionContext(id)?.session)
        #expect(rt.runningCommand == nil && SessionCard.summary(session: session, branchName: "main", runtime: rt).text == "Terminal en main.")
        terminal.sendInput([3])
        #expect(await waitUntil { store.tick(); return rt.foreground == nil })
        terminal.sendInput(Array("exit\r".utf8)[...])
        #expect(await waitUntil { !terminal.isProcessRunning })
    }

    @Test("⌘K la encuentra por lo que corre")
    func switcher() throws {
        let t = try Terminals([Session(name: "Terminal 1", kind: .shell), Session(name: "Terminal 2", kind: .shell)])
        #expect(QuickSwitcher.find("npm run", in: t.store).isEmpty)
        try t.run("npm run dev", in: 1)
        t.store.tick()
        t.store.tick()
        #expect(QuickSwitcher.find("npm run", in: t.store).map(\.target) == [.session(t.ids[1])])
        #expect(QuickSwitcher.find("npm run", in: t.store).map(\.title) == ["npm run dev"])
    }

    @Test("La tarjeta del Inicio y el menú Ir dicen el mismo nombre que la pestaña, sin la línea entera que pone el shell")
    func sameName() async throws {
        let sessions = [Session(name: "Terminal 1", kind: .shell), Session(name: "Cola", kind: .shell, autoNamed: false)]
        let t = try Terminals(sessions)
        try t.run("npm run dev", in: 0)
        try t.run("php artisan queue:work", in: 1)
        t.store.tick()
        t.store.tick()
        let project = t.store.repoProjects[0], branch = project.branches[0]
        let (tabs, _) = ProjectTabs.make(project)
        #expect(tabs.map { HiveNavigator.menuTitle($0, showBranch: false, in: t.store) } == ["npm run dev", "Cola"])
        #expect(HiveNavigator.menuTitle(tabs[0], showBranch: true, in: t.store) == "npm run dev · main")

        let rt = try t.rt()
        rt.title = "npm run dev --token hunter2"
        #expect(SessionCard.summary(session: sessions[0], branchName: "main", runtime: rt).text == "Terminal en main.")
        // La tarjeta se dibuja igual que la de una sesión que se llama así.
        var named = sessions[0]
        named.name = "npm run dev"
        named.autoNamed = false
        var drawn: [Data] = []
        for session in [sessions[0], named] {
            let reps = await Snapshot.render(HomeSessionCard(project: project, branch: branch, session: session).environment(t.store),
                                             size: CGSize(width: 340, height: 100), name: "comando-tarjeta-inicio", defaults: SnapshotDefaults().defaults)
            drawn.append(try #require(reps.first?.tiffRepresentation))
        }
        #expect(drawn[0] == drawn[1])
    }

    @Test("La tarjeta de una Terminal nunca dice el título que pone el shell: puede ser la línea entera, con sus claves")
    func shellTitle() throws {
        let t = try Terminals()
        let session = try #require(t.store.sessionContext(t.ids[0])?.session)
        let rt = try t.rt(), terminal = try #require(rt.terminal)
        func card() -> String { SessionCard.summary(session: session, branchName: "main", runtime: rt).text }
        rt.title = "while true; do curl -H 'Authorization: Bearer hunter2' localhost; done"
        // Recién escrito, antes de la primera mirada.
        #expect(card() == "Terminal en main.")
        // Cada vuelta es otro proceso: nunca se llega a saber qué corre.
        for group in pid_t(100)...103 {
            try t.run("curl localhost", group: group)
            t.store.tick()
            #expect(rt.runningCommand == nil && rt.foreground != nil && card() == "Terminal en main.")
        }
        // Un `( … )` es una copia del shell, sin nombre.
        t.running[ObjectIdentifier(terminal)] = ForegroundCommand(group: 200, label: nil)
        t.pass(3)
        #expect(rt.runningCommand == nil && rt.foreground != nil && card() == "Terminal en main.")
        // Y hay shells que no lo cambian al terminar.
        try t.run(nil)
        t.pass(1)
        #expect(card() == "Terminal en main.")
    }

    @Test("Se ve en las pestañas, en el árbol, en las tarjetas y en ⌘K")
    func views() async throws {
        let sessions = [Session(name: "Validar stock", kind: .claude), Session(name: "Terminal 1", kind: .shell),
                        Session(name: "Terminal 2", kind: .shell), Session(name: "Cola", kind: .shell, autoNamed: false)]
        let t = try Terminals(sessions)
        try t.run("npm run dev", in: 1)
        try t.run("php artisan queue:work", in: 3)
        t.store.tick()
        t.store.tick()
        #expect(AllTabsMenu.title(sessions[1], try t.rt(1)).hasPrefix("npm run dev · "))
        #expect(AllTabsMenu.title(sessions[3], try t.rt(3)).hasPrefix("Cola · "))
        let defaults = SnapshotDefaults()
        t.store.select(.branch(t.store.repoProjects[0].branches[0].id))
        for (view, size, name) in [(AnyView(CompactLayout()), CGSize(width: 1920, height: 500), "comando-pestanas-1920"),
                                   (AnyView(SidebarView()), CGSize(width: 300, height: 400), "comando-arbol"),
                                   (AnyView(QuickSwitcher(query: "npm run")), CGSize(width: 600, height: 520), "comando-buscador")] {
            let reps = await Snapshot.render(view.environment(t.store), size: size, name: name, defaults: defaults.defaults, settle: 0.6)
            #expect(reps.count == 2)
        }
    }
}

@MainActor
@Suite("Terminal: avisar que terminó algo largo", .serialized)
struct TerminalFinishedTests {
    @Test("Dice qué terminó y cuánto tardó, y la pestaña queda sin ver hasta que la abrís")
    func finished() throws {
        let t = try Terminals()
        t.world.appActive = true
        try t.finish("npm run build", after: 134)
        #expect(t.world.notifier.posts == [.init(sessionId: t.ids[0], title: "ecommerce › main", subtitle: "Terminal 1 · Terminó",
                                                 body: "«npm run build» tardó 2:14.", kind: .info)])
        #expect(try t.rt().unseen && t.world.badge == "1")
        #expect(try t.rt().status == .idle)
        t.store.activate(t.ids[0])
        #expect(try !t.rt().unseen && t.world.badge == nil)
    }

    @Test("Cuenta igual en el Dock, el riel, el proyecto y el Inicio; la tarjeta dice qué terminó y si falló, y al verla deja de contar", arguments: [
        (ProcessEnding.code(1), "«npm run dev» falló con el código 1 después de 0:43.", true),
        (.signal(9), "«npm run dev» se cortó después de 0:43.", true),
        (.code(0), "«npm run dev» terminó en 0:43.", false),
    ])
    func counts(ending: ProcessEnding, text: String, failed: Bool) throws {
        // La Terminal es la que usaste hace más: entre las recientes no entraría.
        let later = Date.reference.addingTimeInterval(60)
        let agents = (1...12).map { Session(name: "Claude \($0)", kind: .claude, createdAt: .reference, lastActivityAt: later) }
        let t = try Terminals([Session(name: "Terminal 1", kind: .shell)] + agents)
        let store = t.store, id = t.ids[0]
        t.ending = ending
        try t.finish("npm run dev", after: 43)
        let project = store.repoProjects[0], session = try #require(store.sessionContext(id)?.session), rt = try t.rt()
        func groups() -> [HomeSessionGroups.Group] { HomeSessionGroups.build(projects: store.projects, columns: 5, places: store.homePlaces) }
        func waiting() -> [UUID] { groups().filter { $0.glyph == .pending }.flatMap(\.items).map(\.id) }
        #expect(t.world.badge == "1" && store.activity(of: project) == Activity(pending: 1))
        #expect(waiting() == [id] && store.homePlaces.count(.attention, .failed, .waiting) == 1)
        #expect(SessionCard.summary(session: session, branchName: "main", runtime: rt) == .init(text: text, isNotice: true, failed: failed))
        #expect(rt.news?.date == t.world.now.addingTimeInterval(-1))
        #expect(rt.notice == nil, "no abre una franja dentro de la sesión")
        #expect(rt.status.explained(by: rt.headline, kind: .shell) == "Abierta: \(text)")
        // No se le contesta nada a un shell.
        #expect(HomeCardAction.of(gate: store.replyGate(id), hasReply: false, hasDraft: false) == nil)

        store.select(.session(id))
        store.activate(id)
        store.select(nil)
        #expect(t.world.badge == nil && store.activity(of: project) == Activity())
        #expect(waiting().isEmpty && store.homePlaces.count(.attention, .failed, .waiting) == 0)
        #expect(SessionCard.summary(session: session, branchName: "main", runtime: rt).text == "Terminal en main.")
    }

    @Test("En «Tu turno» va primera, porque recién terminó, y ⌘J la deja para el final")
    func order() throws {
        let t = try Terminals([Session(name: "Vieja", kind: .claude), Session(name: "Terminal 1", kind: .shell), Session(name: "Menos vieja", kind: .claude)])
        let store = t.store, (old, terminal, recent) = (t.ids[0], t.ids[1], t.ids[2])
        for id in [old, recent] {
            store.handle([HiveEvent(sessionId: id, source: "claude", name: "Stop", payload: ["last_assistant_message": "Listo."])])
            t.world.advance(30 * 60)
        }
        try t.finish("npm run dev", after: 43, in: 1)
        let groups = HomeSessionGroups.build(projects: store.projects, columns: 5, places: store.homePlaces)
        #expect(groups.map(\.glyph) == [.pending] && groups.first?.items.map(\.id) == [terminal, recent, old])
        var visited: [UUID] = []
        while HiveNavigator.goToNextWaiting(store), let id = HiveNavigator.selectedSession(store)?.session.id {
            visited.append(id)
            store.activate(id)
        }
        #expect(visited == [old, recent, terminal])
    }

    @Test("La tarjeta de una Terminal que falló, en el Inicio y en la rama")
    func cards() async throws {
        let sessions = [Session(name: "Terminal 1", kind: .shell), Session(name: "Terminal 2", kind: .shell),
                        Session(name: "Claude 1", kind: .claude, lastMessage: "Listo: los tests pasan.")]
        let t = try Terminals(sessions)
        t.ending = .code(1)
        try t.finish("npm run dev", after: 43)
        t.ending = .code(0)
        try t.finish("php artisan test", after: 134, in: 1)
        t.store.select(nil)
        let defaults = SnapshotDefaults()
        var reps = await Snapshot.render(CompactLayout().environment(t.store), size: CGSize(width: 1920, height: 500), name: "terminal-fallo-inicio-1920",
                                         defaults: defaults.defaults, settle: 0.6)
        reps += await Snapshot.render(NavigationStack { BranchDetailView(branchId: t.store.repoProjects[0].branches[0].id) }.environment(t.store),
                                      size: CGSize(width: 1100, height: 500), name: "terminal-fallo-rama", defaults: defaults.defaults)
        #expect(reps.count == 4)
    }

    @Test("«Falló» solo con el código de salida; si lo cortó una señal, «Se cortó»", arguments: [
        (ProcessEnding.code(1), "Falló", "«npm test» salió con el código 1 después de 0:30."),
        (.signal(9), "Se cortó", "«npm test» se cortó después de 0:30."),
        (.unknown, "Terminó", "«npm test» tardó 0:30."),
    ])
    func endings(ending: ProcessEnding, label: String, body: String) throws {
        let t = try Terminals()
        t.ending = ending
        try t.finish("npm test", after: 30)
        #expect(t.world.notifier.posts.map(\.subtitle) == ["Terminal 1 · \(label)"])
        #expect(t.world.notifier.posts.map(\.body) == [body])
    }

    @Test("Nada si la estás mirando, si es corto, si lo cerraste con una tecla o si lo apagaste en Ajustes")
    func quiet() throws {
        let t = try Terminals()
        t.world.appActive = true
        t.store.select(.session(t.ids[0]))
        try t.finish("npm run build", after: 60)
        t.store.select(nil)
        try t.finish("npm run lint", group: 101, after: 9)
        // `q` en less.
        try t.run("less registro.log", group: 102)
        t.pass(120)
        t.store.userInput(t.ids[0], Array("q".utf8)[...])
        try t.run(nil)
        t.pass(3)
        // Ctrl+C, y tarda más que el margen de la tecla en cerrarse.
        try t.run("docker compose up", group: 105)
        t.pass(120)
        t.store.userInput(t.ids[0], [3][...])
        t.pass(20)
        t.ending = .code(130)
        try t.run(nil)
        t.pass(3)
        t.ending = .code(0)
        t.world.settings.notifiesLongCommands = false
        try t.finish("npm run build", group: 103, after: 60)
        #expect(t.world.notifier.posts.isEmpty)
        #expect(try !t.rt().unseen && t.world.badge == nil)
        // Con la app atrás, tenerla elegida no es mirarla.
        t.world.settings.notifiesLongCommands = true
        t.world.appActive = false
        t.store.select(.session(t.ids[0]))
        try t.finish("npm run build", group: 104, after: 60)
        #expect(t.world.notifier.posts.count == 1)
    }

    @Test("Detener, reiniciar o cerrar la sesión no es una novedad")
    func closing() throws {
        let t = try Terminals([Session(name: "Terminal 1", kind: .shell), Session(name: "Terminal 2", kind: .shell)])
        try t.run("npm run dev", in: 0)
        try t.run("npm run dev", in: 1)
        t.pass(60)
        t.store.relaunch(t.ids[0])
        t.store.processExited(t.ids[1], terminal: try #require(try t.rt(1).terminal), code: nil)
        t.running = [:]
        t.pass(5)
        #expect(t.world.notifier.posts.isEmpty)
    }

    @Test("Con zsh: un build que falla, less que cerrás y un proceso suspendido")
    func realShell() async throws {
        let world = TestWorld()
        var real = world.environment
        real.processes = TerminalProcessStarter()
        let store = AppStore(environment: real)
        let branch = try #require(store.scratchProject?.branches.first)
        store.requestNewSession(branchId: branch.id, kind: .shell)
        let id = try #require(store.scratchProject?.branches.first?.sessions.last).id
        store.activate(id)
        let rt = try #require(store.runtimes[id])
        let terminal = try #require(rt.terminal)
        defer { terminal.hangUp(grace: 0.4) }
        #expect(await waitUntil { terminal.isProcessRunning })
        /// Escribe el comando y, cuando arranca, hace como que pasaron 40 segundos.
        func run(_ line: String) async {
            terminal.sendInput(Array("\(line)\r".utf8)[...])
            #expect(await waitUntil { store.tick(); return rt.foreground != nil }, "no arrancó \(line)")
            world.advance(40)
        }
        func prompt() async {
            #expect(await waitUntil { store.tick(); return rt.foreground == nil })
            store.tick()
        }
        await run("sh -c 'sleep 1.5; exit 3'")
        await prompt()
        #expect(world.notifier.posts.map(\.subtitle) == ["\(try #require(store.sessionContext(id)).session.name) · Falló"])
        #expect(world.notifier.posts.first?.body == "«sh» salió con el código 3 después de 0:40.")

        await run("sleep 1.5 | cat")
        #expect(rt.foreground?.isPipeline == true)
        await prompt()
        #expect(world.notifier.posts.count == 2 && world.notifier.posts.last?.subtitle.hasSuffix("Terminó") == true)

        await run("less /etc/services")
        try await Task.sleep(for: .milliseconds(300))
        terminal.sendInput(Array("q".utf8)[...])
        await prompt()
        #expect(world.notifier.posts.count == 2, "less lo cerraste vos")

        await run("sleep 30")
        kill(-(try #require(rt.foreground?.group)), SIGTSTP)
        await prompt()
        #expect(world.notifier.posts.count == 2, "suspendido no es terminado")
        terminal.sendInput(Array("kill %1; exit\r".utf8)[...])
        terminal.sendInput(Array("exit\r".utf8)[...])
        #expect(await waitUntil { !terminal.isProcessRunning })
    }
}

@MainActor
@Suite("Terminal: cómo seleccionar cuando el programa usa el mouse", .serialized)
struct CapturedDragTests {
    /// Una sesión en una ventana, con un mouse que solo existe para ella.
    @MainActor private final class Bench {
        let t: Terminals
        let window: NSWindow
        let terminal: HiveTerminalView
        var notice: String? { t.store.undoAction?.message }

        init(_ kind: SessionKind = .shell) throws {
            _ = NSApplication.shared
            t = try Terminals([Session(name: "\(kind.defaultName) 1", kind: kind)])
            terminal = try #require(try t.rt().terminal)
            window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 600, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = terminal
            terminal.receive(Array("uno dos tres cuatro\r\n".utf8)[...])
        }

        func useMouse(_ on: Bool = true) { terminal.receive(Array("\u{1B}[?1002\(on ? "h" : "l")\u{1B}[?1006\(on ? "h" : "l")".utf8)[...]) }

        func drag(by distance: CGFloat = 80, flags: NSEvent.ModifierFlags = []) throws {
            func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 292), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            terminal.mouseDown(with: try event(.leftMouseDown, 20))
            for step in 1...4 { terminal.mouseDragged(with: try event(.leftMouseDragged, 20 + distance * CGFloat(step) / 4)) }
            terminal.mouseUp(with: try event(.leftMouseUp, 20 + distance))
        }

        /// Pasaron los segundos que dura el aviso.
        func dismiss() { t.store.undoAction = nil }
    }

    @Test("Lo dice una vez por programa, y con ⇧ se selecciona")
    func oncePerProgram() throws {
        let bench = try Bench()
        defer { bench.window.close() }
        try bench.t.run("htop")
        // Sin mouse tomado, arrastrar selecciona y no hay nada que explicar.
        try bench.drag()
        #expect(bench.notice == nil && bench.terminal.getSelection()?.isEmpty == false)
        bench.useMouse()
        try bench.drag(by: 6)
        #expect(bench.notice == nil, "un clic que se movió apenas")
        try bench.drag(flags: .shift)
        #expect(bench.notice == nil && bench.terminal.getSelection()?.isEmpty == false)
        try bench.drag()
        #expect(bench.notice == "«htop» usa el mouse. Para seleccionar texto, arrastrá con ⇧.")
        bench.dismiss()
        try bench.drag()
        #expect(bench.notice == nil, "ya se dijo")
        try bench.t.run("vim nota.txt", group: 101)
        try bench.drag()
        #expect(bench.notice == "«vim» usa el mouse. Para seleccionar texto, arrastrá con ⇧.")
    }

    @Test("Con un agente no, ni en su sesión ni abierto desde una Terminal")
    func agents() throws {
        let session = try Bench(.claude)
        defer { session.window.close() }
        session.useMouse()
        try session.drag()
        #expect(session.notice == nil)
        let inTerminal = try Bench()
        defer { inTerminal.window.close() }
        try inTerminal.t.run("claude")
        inTerminal.useMouse()
        try inTerminal.drag()
        #expect(inTerminal.notice == nil)
    }

    @Test("No le saca el lugar a «Deshacer»: lo dice la próxima vez")
    func undoFirst() throws {
        let bench = try Bench()
        defer { bench.window.close() }
        bench.useMouse()
        bench.t.store.showNotice("Archivaste «Claude 1»")
        try bench.drag()
        #expect(bench.notice == "Archivaste «Claude 1»")
        bench.dismiss()
        try bench.drag()
        #expect(bench.notice == "Este programa usa el mouse. Para seleccionar texto, arrastrá con ⇧.")
    }
}
