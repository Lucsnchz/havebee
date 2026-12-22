import Foundation
import HiveCore
import Testing
@testable import HiveKit

/// Dos sesiones, una al lado de la otra: qué abre, qué reemplaza y qué cierra cada cosa.
@MainActor
@Suite("Dos sesiones, una al lado de la otra")
struct StoreBesideTests {
    /// Lo que se ve: «A|B*» (la del asterisco tiene el teclado), o «A*» si está sola.
    private func panes(_ w: TabsWorld) -> String {
        guard case .session(let id)? = w.store.selection else { return "-" }
        let names = Dictionary(uniqueKeysWithValues: w.project.allSessions.map { ($0.id, $0.name) })
        return (w.store.openPair.map { [$0.left, $0.right] } ?? [id]).map { names[$0]! + ($0 == id ? "*" : "") }.joined(separator: "|")
    }

    private func opened(_ name: String = "A") throws -> TabsWorld {
        let w = try TabsWorld()
        w.store.select(.session(w.id(name)))
        return w
    }

    @Test("«Ver al lado» la pone a la derecha sin sacarte el teclado; otra ocupa su lugar y repetirlo la cierra")
    func viewBeside() throws {
        let w = try opened()
        #expect(panes(w) == "A*")
        w.store.viewBeside(w.id("B"))
        #expect(panes(w) == "A*|B")
        w.store.viewBeside(w.id("X"))
        #expect(panes(w) == "A*|X")
        w.store.viewBeside(w.id("X"))
        #expect(panes(w) == "A*")
        // Cerrar un panel no es cerrar la sesión.
        #expect(w.tabs == "A B C X Y" && w.store.undoAction == nil)
        // La misma en los dos paneles no se puede, y sin una sesión abierta no hay de qué estar al lado: se abre.
        w.store.viewBeside(w.id("A"))
        #expect(panes(w) == "A*")
        w.store.select(.project(w.projectId))
        #expect(!w.store.canViewBeside(w.id("B")))
        w.store.viewBeside(w.id("B"))
        #expect(panes(w) == "B*")
    }

    @Test("Elegir una de las dos pasa el teclado; elegir otra reemplaza a la que lo tenía")
    func choosing() throws {
        let w = try opened()
        w.store.viewBeside(w.id("B"))
        w.store.select(.session(w.id("B")))
        #expect(panes(w) == "A|B*")
        w.store.select(.session(w.id("C")))
        #expect(panes(w) == "A|C*")
        w.store.focusPane(.left)
        #expect(panes(w) == "A*|C" && w.store.focusTerminalRequest == w.id("A"))
        w.store.select(.session(w.id("Y")))
        #expect(panes(w) == "Y*|C")
        // Una sesión nueva también va donde estás escribiendo.
        w.store.createSession(branchId: w.branch("main").id, kind: .claude)
        #expect(panes(w).hasSuffix("*|C") && panes(w) != "Y*|C")
    }

    @Test("⌘D abre y cierra: queda la del teclado, y repetirlo vuelve a armar el mismo par")
    func toggle() throws {
        let w = try opened()
        w.store.projects.updateSession(w.id("X")) { $0.lastActivityAt = .reference.addingTimeInterval(60) }
        w.store.toggleBeside()
        #expect(panes(w) == "A*|X") // la última que usaste
        w.store.select(.session(w.id("X")))
        w.store.toggleBeside()
        #expect(panes(w) == "X*")
        w.store.toggleBeside()
        #expect(panes(w) == "A|X*")
        // La ✕ del segundo panel deja el primero, con el teclado.
        w.store.closeSecondPane()
        #expect(panes(w) == "A*" && w.store.focusTerminalRequest == w.id("A"))
        // Desde otra sesión no revive el par anterior.
        w.store.select(.session(w.id("C")))
        w.store.toggleBeside()
        #expect(panes(w) == "C*|X")
    }

    @Test("Sin otra sesión en el proyecto, ⌘D lo dice")
    func alone() throws {
        let w = try TabsWorld([("main", ["A"])])
        w.store.toggleBeside()
        #expect(w.store.undoAction == nil) // en el Resumen no hay nada que partir
        w.store.select(.session(w.id("A")))
        w.store.toggleBeside()
        #expect(panes(w) == "A*" && w.store.undoAction?.message == "No hay otra sesión en «tienda» para ver al lado")
    }

    @Test("El par es del proyecto: vuelve al volver, y al abrir Havebee de nuevo")
    func remembered() async throws {
        let w = try opened()
        let other = GitRepo(name: "otro")
        await w.store.addProject(at: other.path)
        let otherId = try #require(w.store.projects.first { $0.path == other.path }?.id)
        w.store.select(.session(w.id("A")))
        w.store.viewBeside(w.id("X"))
        w.store.select(.session(w.id("X")))
        w.store.openProject(otherId)
        #expect(w.store.openPair == nil)
        w.store.openProject(w.projectId)
        #expect(panes(w) == "A|X*")

        let again = w.world.makeStore()
        #expect(again.selection == .session(w.id("X")) && again.openPair == SessionPair(left: w.id("A"), right: w.id("X")))
        // El Resumen no lo cierra.
        w.store.select(.project(w.projectId))
        w.store.select(.session(w.id("A")))
        #expect(panes(w) == "A*|X")
        // Un cierre también se recuerda.
        w.store.toggleBeside()
        #expect(w.world.makeStore().openPair == nil)
    }

    @Test("Un estado guardado con un par que ya no existe abre la que queda")
    func staleState() throws {
        let w = try opened()
        try StateStore(file: w.world.paths.stateFile).save(HiveState(
            projects: w.store.projects, selection: .session(w.id("A")),
            pairs: [w.projectId: SessionPair(left: w.id("A"), right: UUID()), UUID(): SessionPair(left: w.id("A"), right: w.id("B"))]))
        let again = w.world.makeStore()
        #expect(again.selection == .session(w.id("A")) && again.pairs.isEmpty)
    }

    @Test("Archivar una deja la otra a todo el ancho, y deshacer vuelve a poner las dos")
    func archive() throws {
        for (name, left) in [("A", "B*"), ("B", "A*")] {
            let w = try opened("C")
            w.store.select(.session(w.id("A")))
            w.store.viewBeside(w.id("B"))
            w.store.archive(w.id(name))
            #expect(panes(w) == left)
            w.store.performUndo()
            #expect(panes(w) == "A*|B")
        }
        // Si en el medio te fuiste a otra, deshacer no la mueve.
        let w = try opened()
        w.store.viewBeside(w.id("B"))
        w.store.archive(w.id("B"))
        w.store.select(.session(w.id("C")))
        w.store.performUndo()
        #expect(panes(w) == "C*")
        // Y sacarla del archivo otro día abre esa sola.
        w.store.viewBeside(w.id("X"))
        w.store.archive(w.id("X"))
        w.store.unarchive(w.id("X"))
        #expect(panes(w) == "X*")
    }

    @Test("Quitar una, o la rama donde estaba, deja la otra")
    func remove() async throws {
        let w = try opened()
        w.store.viewBeside(w.id("B"))
        await w.store.performRemove(.session(w.id("A")))
        #expect(panes(w) == "B*")
        w.store.viewBeside(w.id("X"))
        w.store.select(.session(w.id("X")))
        w.store.dropBranch(w.branch("checkout").id)
        #expect(panes(w) == "B*" && w.store.pairs.isEmpty)
        // Las dos en la rama que se va: el resumen, como siempre.
        w.store.viewBeside(w.id("C"))
        w.store.dropBranch(w.branch("main").id)
        #expect(w.store.selection == .project(w.projectId))
    }

    @Test("Si una se va a otra computadora queda la otra sola; si se va la del teclado, no te pasa a escribir en la de al lado")
    func movesAway() throws {
        for (name, left) in [("A", "A*"), ("B", "A*")] {
            let w = try opened()
            w.store.viewBeside(w.id("B"))
            w.store.projects.updateSession(w.id(name)) { $0.elsewhere = "otra-mac" }
            #expect(panes(w) == left && w.store.pairs.isEmpty)
        }
        // Y no se la puede poner al lado.
        let w = try opened()
        w.store.projects.updateSession(w.id("B")) { $0.elsewhere = "otra-mac" }
        #expect(!w.store.canViewBeside(w.id("B")))
        w.store.select(.session(w.id("B")))
        w.store.toggleBeside()
        #expect(panes(w) == "B*" && w.store.undoAction?.message.contains("otra computadora") == true)
        // Con el par abierto, mirarla no lo desarma: al volver a una de las dos, siguen juntas.
        w.store.select(.session(w.id("A")))
        w.store.viewBeside(w.id("C"))
        w.store.select(.session(w.id("B")))
        #expect(panes(w) == "B*")
        w.store.select(.session(w.id("C")))
        #expect(panes(w) == "A|C*")
    }

    @Test("Si archivás una desde otra computadora, acá también se cierra y queda la otra")
    func archivedElsewhere() throws {
        for (name, left) in [("A", "B*"), ("B", "A*")] {
            let w = try opened()
            w.store.viewBeside(w.id("B"))
            for name in ["A", "B"] { w.store.launch(w.id(name)) }
            var new = w.project
            new.branches[0].sessions[name == "A" ? 0 : 1].archivedAt = .reference
            w.store.replaceSyncedProject(w.project, with: new)
            #expect(panes(w) == left && w.store.pairs.isEmpty)
            #expect(w.store.runtimes[w.id(name)]?.terminal == nil && w.store.runtimes[w.id(name)]?.isRunning == false)
            #expect((w.store.undoAction?.message == "Archivaste «A» en otra computadora") == (name == "A"))
        }
        // Sola: el resumen de su rama, no otra sesión que no elegiste.
        let w = try opened()
        var new = w.project
        new.branches[0].sessions[0].archivedAt = .reference
        w.store.replaceSyncedProject(w.project, with: new)
        #expect(w.store.selection == .branch(w.branch("main").id))
        // Una que ya estaba archivada no cambia nada.
        w.store.select(.session(w.id("B")))
        new.color = .purple
        w.store.replaceSyncedProject(w.project, with: new)
        #expect(panes(w) == "B*")
    }

    @Test("Hacer el checkout que esperaban las dos lanza las dos, no solo la que tocaste")
    func checkout() async throws {
        for creates in [false, true] {
            let world = TestWorld(), repo = GitRepo(name: "tienda")
            let made = ProcessCommandRunner().run("/usr/bin/git", ["branch", "feature"], cwd: repo.path, environment: [:])
            #expect(made.ok, "\(made.errorMessage)")
            let sessions = ["A", "B"].map { Session(name: $0, kind: .claude, createdAt: .reference) }
            let feature = Branch(name: "feature", mode: .main, sessions: sessions)
            let project = Project(name: "tienda", path: repo.path, branches: [Branch(name: "main", mode: .main), feature])
            try StateStore(file: world.paths.stateFile).save(HiveState(
                projects: [project], selection: .session(sessions[0].id), mainHeads: [project.id: "main"],
                pairs: [project.id: SessionPair(left: sessions[0].id, right: sessions[1].id)]))
            let store = world.makeStore()
            await store.refreshGitNow()
            for session in sessions { store.activate(session.id) }
            #expect(world.processes.launches.isEmpty)
            if creates { store.requestNewSession(branchId: feature.id, kind: .codex) } else { store.openInactiveSession(sessions[0].id) }
            #expect(await store.performCheckout(try #require(store.pendingCheckout)))
            if creates, case .session(let id)? = store.selection { store.activate(id) }
            #expect(store.shownSessions.count == 2 && store.shownSessions.allSatisfy { store.runtimes[$0]?.isRunning == true }, "\(creates)")
            #expect(world.processes.launches.count == 2)
        }
    }

    @Test("Si una sola pasa a otra rama, el panel se cierra; si van las dos, siguen juntas")
    func changesBranch() throws {
        for (running, left) in [(["A"], "A*"), (["B"], "A*"), (["A", "B"], "A*|B")] {
            let w = try TabsWorld([("main", ["A", "B", "C"]), ("otra", ["X"])])
            w.store.select(.session(w.id("A")))
            w.store.viewBeside(w.id("B"))
            for name in running { w.store.launch(w.id(name)) }
            w.store.followHead(branchId: w.branch("main").id, to: "otra")
            #expect(panes(w) == left, "\(running)")
            #expect(Set(w.branch("otra").sessions.map(\.name)) == Set(running + ["X"]))
        }
    }

    @Test("Las dos cuentan como vistas: ni aviso ni «sin ver», salvo que la de al lado no entre o la app esté atrás")
    func seen() throws {
        let w = try opened(), store = w.store
        w.world.appActive = true
        store.viewBeside(w.id("B"))
        func finish(_ name: String) -> Bool {
            let rt = store.runtimes[w.id(name)]!
            rt.unseen = false
            store.setStatus(rt, .working)
            store.setStatus(rt, .waiting, notify: "Listo")
            return rt.unseen
        }
        #expect(!finish("A") && !finish("B") && w.world.notifier.posts.isEmpty)
        #expect(finish("C") && w.world.notifier.posts.map(\.sessionId) == [w.id("C")])
        // No entra: no la ves.
        store.pairFits = false
        #expect(store.shownSessions == [w.id("A")] && finish("B") && !finish("A"))
        store.pairFits = true
        // Con la app atrás no ves ninguna; al volver, las dos quedan vistas.
        w.world.appActive = false
        #expect(finish("A") && finish("B"))
        w.world.appActive = true
        store.appBecameActive()
        #expect(store.runtimes[w.id("A")]?.unseen == false && store.runtimes[w.id("B")]?.unseen == false)
        #expect(store.runtimes[w.id("C")]?.unseen == true)
    }

    @Test("Abiertas antes de saber la rama de su carpeta, se lanzan las dos al confirmarla")
    func bothLaunch() async throws {
        let world = TestWorld(), repo = GitRepo(name: "tienda")
        let sessions = ["A", "B", "C"].map { Session(name: $0, kind: .claude, createdAt: .reference) }
        let project = Project(name: "tienda", path: repo.path, branches: [Branch(name: "main", mode: .main, sessions: sessions)])
        try StateStore(file: world.paths.stateFile).save(HiveState(
            projects: [project], selection: .session(sessions[1].id), mainHeads: [project.id: "main"],
            pairs: [project.id: SessionPair(left: sessions[0].id, right: sessions[1].id)]))
        let store = world.makeStore()
        for session in sessions { store.activate(session.id) }
        #expect(world.processes.launches.isEmpty)
        await store.refreshGitNow()
        #expect(sessions.map { store.runtimes[$0.id]?.terminal != nil } == [true, true, false])
    }
}
