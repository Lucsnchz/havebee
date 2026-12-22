import Foundation
import HiveCore
import Testing
@testable import HiveKit

@MainActor
@Suite("Store: git no responde")
struct StoreGitProblemTests {
    @Test("Un git que falla no apaga la rama: queda la última conocida y se vuelve a leer enseguida")
    func keepsLastBranch() async throws {
        let world = TestWorld(), breakable = BreakableGit(), directories = FakeDirectories()
        world.git = breakable.git
        world.directories = directories
        world.appActive = true
        let store = world.makeStore()
        let repo = GitRepo(), other = GitRepo(name: "otro")
        await store.addProject(at: repo.path)
        await store.addProject(at: other.path)
        #expect(await waitUntil { store.refreshTask == nil })
        await store.refreshGitNow()
        let project = try #require(store.repoProjects.first { samePath($0.path, repo.path) })
        let branches = try #require(store.repositoryBranches[project.id])
        #expect(!branches.local.isEmpty)

        breakable.fail()
        directories.loseEvents()
        await store.refreshGitNow(.changed)
        #expect(store.mainHead(of: project.id) == "main")
        #expect(store.isActive(project.branches[0], in: project))
        #expect(store.repositoryBranches[project.id] == branches)
        // Falló en los dos proyectos y se dice una sola vez, sin alertas ni cambiar de pantalla.
        #expect(store.gitProblem == GitProblem(message: BreakableGit.license) && store.gitProblemPlaces.isEmpty)
        #expect(store.alert == nil)
        // Una sesión nueva no pide cambiar de rama.
        store.requestNewSession(branchId: project.branches[0].id, kind: .claude)
        #expect(store.pendingCheckout == nil)
        #expect(store.project(project.id)?.branches[0].sessions.count == 1)

        // Sin que macOS avise nada: la próxima revisión de lo que cambió ya vuelve a probar.
        repo.sh("git checkout -q -b otra")
        breakable.repair()
        await store.refreshGitNow(.changed)
        #expect(store.gitProblem == nil)
        #expect(store.mainHead(of: project.id) == "otra")
    }

    @Test("La franja que cerraste no vuelve por lo mismo; por otro problema, o si se arregló y volvió, sí")
    func hiding() async throws {
        let world = TestWorld(), breakable = BreakableGit()
        world.git = breakable.git
        let store = world.makeStore()
        let repo = GitRepo()
        await store.addProject(at: repo.path)
        #expect(await waitUntil { store.refreshTask == nil })
        breakable.fail()
        await store.refreshGitNow()
        #expect(store.gitProblem != nil)
        store.hideGitProblem()
        await store.refreshGitNow()
        #expect(store.gitProblem == nil)
        breakable.fail("fatal: Input/output error")
        await store.refreshGitNow()
        #expect(store.gitProblem?.message == "fatal: Input/output error")
        store.hideGitProblem()
        breakable.repair()
        await store.refreshGitNow()
        breakable.fail("fatal: Input/output error")
        await store.refreshGitNow()
        #expect(store.gitProblem != nil)
        // Quitado el proyecto, no queda nada que avisar.
        _ = await store.performRemove(.project(try #require(store.repoProjects.first?.id)))
        #expect(store.gitProblem == nil)
    }

    @Test("Cerrar la franja de un proyecto no tapa el problema de otro, ni la hace volver")
    func hidingOneOfTwo() async throws {
        let world = TestWorld()
        let store = world.makeStore()
        let first = GitRepo(name: "tienda"), second = GitRepo(name: "panel")
        await store.addProject(at: first.path)
        await store.addProject(at: second.path)
        #expect(await waitUntil { store.refreshTask == nil })
        let config = first.path + "/.git/config", good = try String(contentsOfFile: config, encoding: .utf8)
        first.write(".git/config", "esto no es git")
        await store.refreshGitNow()
        let broken = try #require(store.gitProblem)
        // El mensaje dice «.git/config», sin decir de quién.
        #expect(store.gitProblemPlaces == ["tienda"])
        store.hideGitProblem()
        #expect(store.gitProblem == nil && store.gitProblemPlaces.isEmpty)

        // Después falla otra cosa, en el otro proyecto.
        second.write(".git/config", "[core]\n\trepositoryformatversion = 99\n")
        await store.refreshGitNow()
        let other = try #require(store.gitProblem)
        #expect(other != broken && store.gitProblemPlaces == ["panel"])
        store.hideGitProblem()
        await store.refreshGitNow()
        #expect(store.gitProblem == nil, "ninguna de las dos vuelve")

        // La primera se arregla y se vuelve a romper: es otra vez.
        first.write(".git/config", good)
        await store.refreshGitNow()
        first.write(".git/config", "esto no es git")
        await store.refreshGitNow()
        #expect(store.gitProblem == broken)
    }

    @Test("HEAD suelto no es un error: la rama deja de estar activa, como siempre")
    func detached() async throws {
        let world = TestWorld()
        let store = world.makeStore()
        let repo = GitRepo()
        await store.addProject(at: repo.path)
        #expect(await waitUntil { store.refreshTask == nil })
        repo.sh("git checkout -q --detach")
        await store.refreshGitNow()
        let project = try #require(store.repoProjects.first)
        #expect(store.mainHead(of: project.id).isEmpty && !store.isActive(project.branches[0], in: project))
        #expect(store.gitProblem == nil)
    }

    @Test("Agregar una carpeta con git roto muestra el error y no ofrece inicializarla")
    func addProject() async throws {
        let world = TestWorld(), breakable = BreakableGit()
        world.git = breakable.git
        let store = world.makeStore()
        let repo = GitRepo(name: "tienda")
        breakable.fail()
        await store.addProject(at: repo.path)
        var alert = try #require(store.alert)
        #expect(alert.title == "git no responde")
        #expect(alert.message.contains("«tienda»") && alert.message.contains(BreakableGit.license))
        #expect(alert.message.contains("sudo xcodebuild -license accept") && alert.actionTitle == "Copiar el comando")
        #expect(store.repoProjects.isEmpty)

        store.alert = nil
        breakable.fail("fatal: Input/output error")
        await store.addProject(at: repo.path)
        alert = try #require(store.alert)
        #expect(alert.title == "git no responde" && alert.actionTitle == nil)

        // Una carpeta que de verdad no es un repo sigue ofreciendo inicializarla.
        store.alert = nil
        breakable.repair()
        await store.addProject(at: TempDir().path)
        #expect(store.alert?.title == "No es un repositorio git")
    }

    @Test("Abriendo la app con git roto, la sesión espera un segundo intento y arranca con la rama guardada")
    func launchesWithSavedBranch() async throws {
        let world = TestWorld(), breakable = BreakableGit()
        world.git = breakable.git
        let repo = GitRepo()
        let open = Session(name: "Claude 1", kind: .claude)
        let project = Project(name: "repo", path: repo.path, branches: [Branch(name: "main", mode: .main, sessions: [open]),
                                                                       Branch(name: "otra", mode: .main)])
        try StateStore(file: world.paths.stateFile).save(HiveState(projects: [project], selection: .session(open.id),
                                                                   mainHeads: [project.id: "main"]))
        breakable.fail()
        let store = world.makeStore()
        store.activate(open.id)
        await store.confirmSavedHeads()
        #expect(world.processes.launches.isEmpty)
        #expect(!store.headConfirmed(project.branches[0], in: project))
        await store.refreshGitNow()
        #expect(store.runtimes[open.id]?.isRunning == true)
        #expect(world.processes.launches.count == 1)
        // Sigue sin confirmarse: un trabajo cortado no se retoma solo con una rama supuesta.
        #expect(!store.headConfirmed(project.branches[0], in: project))

        // git vuelve y la carpeta estaba en otra: ahí sí se pregunta, como en cualquier cambio de rama.
        repo.sh("git checkout -q -b otra")
        breakable.repair()
        await store.refreshGitNow()
        #expect(store.movedHead(for: open.id) == "otra" && store.alert == nil)
    }

    @Test("La franja se ve en las dos vistas, en oscuro y en claro", arguments: ["tree", "compact"])
    func banner(layout: String) async throws {
        #expect(GitProblemBanner.title(in: []) == "git no responde")
        #expect(GitProblemBanner.title(in: ["panel"]) == "git no responde en «panel»")
        #expect(GitProblemBanner.title(in: ["a", "b", "c", "d"]) == "git no responde en «a», «b», «c» y 1 más")
        let demo = try await DemoData()
        demo.defaults.set(layout, forKey: "layout")
        demo.store.select(.session(demo.claude.id))
        let size = CGSize(width: 1100, height: 640)
        let before = await Snapshot.render(ContentView().environment(demo.store), size: size, name: "git-sin-problema-\(layout)",
                                           defaults: demo.defaults, settle: 0.6)
        demo.store.gitProblems[demo.project.id] = GitProblem(message: BreakableGit.license)
        let after = await Snapshot.render(ContentView().environment(demo.store), size: size, name: "git-no-responde-\(layout)",
                                          defaults: demo.defaults, settle: 0.6)
        for (clean, problem) in zip(before, after) {
            // El medio de la franja: fondo oscuro con texto donde antes no había nada de eso.
            let x = clean.pixelsWide / 2 - 340, y = 170
            #expect(clean.colorAt(x: x, y: y) != problem.colorAt(x: x, y: y))
        }
    }
}
