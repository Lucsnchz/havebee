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
    let ids: [UUID]

    init(_ sessions: [Session] = [Session(name: "Terminal 1", kind: .shell)]) throws {
        ids = sessions.map(\.id)
        let branch = Branch(name: "main", mode: .main, sessions: sessions)
        let project = Project(name: "ecommerce", path: folder.path, branches: [branch])
        try StateStore(file: world.paths.stateFile).save(HiveState(projects: [project], expanded: [project.id, branch.id]))
        var environment = world.environment
        let table = Table()
        environment.foregroundCommand = { table.owner?.running[ObjectIdentifier($0)] }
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
        // Un script con su intérprete, un argumento suelto y una clave.
        let script = world.home.appendingPathComponent("servidor.sh")
        try "#!/bin/sh\nsleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        terminal.sendInput(Array("CLAVE=hunter2 \(script.path) local --token hunter2\r".utf8)[...])
        #expect(await waitUntil { store.tick(); return rt.runningCommand == "servidor.sh local" })
        store.saveNow()
        let saved = try String(contentsOf: world.paths.stateFile, encoding: .utf8)
        #expect(!saved.contains("servidor.sh") && !saved.contains("hunter2"))
        terminal.sendInput([3])
        #expect(await waitUntil { store.tick(); return rt.runningCommand == nil })
        terminal.sendInput(Array("exit\r".utf8)[...])
        #expect(await waitUntil { !terminal.isProcessRunning })
    }

    @Test("Se ve en las pestañas, en el árbol y en las tarjetas")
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
                                   (AnyView(SidebarView()), CGSize(width: 300, height: 400), "comando-arbol")] {
            let reps = await Snapshot.render(view.environment(t.store), size: size, name: name, defaults: defaults.defaults, settle: 0.6)
            #expect(reps.count == 2)
        }
    }
}
