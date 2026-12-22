import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
@Suite("Resumen: ramas que ya están en main", .serialized)
struct StoreMergedBranchesTests {
    /// Un proyecto publicado con un worktree por nombre, cada uno con un commit propio publicado.
    func setup(_ names: [String], world: TestWorld, repo: GitRepo) async throws -> (AppStore, UUID) {
        _ = repo.addRemote()
        let store = world.makeStore()
        await store.addProject(at: repo.path)
        let project = try #require(store.repoProjects.first)
        for name in names {
            #expect(await store.createBranch(.init(projectId: project.id, name: name, isNew: true, mode: .worktree)) == nil)
            let path = try #require(try branch(name, store).worktreePath)
            #expect(repo.sh("echo \(name) > '\(name.replacingOccurrences(of: "/", with: "-")).txt' && git add -A && git commit -q -m trabajo && git push -q -u origin HEAD 2>&1", in: path).ok)
        }
        return (store, project.id)
    }

    func branch(_ name: String, _ store: AppStore) throws -> Branch {
        try #require(store.repoProjects.first?.branches.first { $0.name == name })
    }

    /// Mergea en el remoto sin tocar las ramas de esta computadora, como el botón de GitLab.
    func mergeRemotely(_ name: String, _ repo: GitRepo, squash: Bool = false, deletes: Bool = false) {
        let lab = repo.dir.url.path + "/lab-" + UUID().uuidString
        let merge = squash ? "git merge -q --squash origin/\(name) && git commit -q -m MR" : "git merge -q --no-ff origin/\(name)"
        let r = repo.sh("""
        git clone -q "$(git remote get-url origin)" \(shellQuote(lab)) && cd \(shellQuote(lab)) && git config user.email a@b.c && git config user.name Lab \
        && git config commit.gpgsign false && \(merge) && git push -q origin main 2>&1 \(deletes ? "&& git push -q origin --delete \(name) 2>&1" : "")
        """)
        #expect(r.ok, "\(r.errorMessage) \(r.stdout)")
    }

    @Test("Con el Resumen abierto, traer cambios marca la rama mergeada; con otra cosa abierta no se lee")
    func marksAfterFetching() async throws {
        let world = TestWorld(), repo = GitRepo()
        let (store, project) = try await setup(["pagos", "envios"], world: world, repo: repo)
        await store.refreshGitNow()
        #expect(store.mergedBranches[project] == nil) // Está abierta la rama, no el Resumen.
        store.select(.project(project))
        await store.refreshGitNow()
        #expect(await waitUntil { store.mergedBranches[project] != nil })
        #expect(store.mergedBranches[project]?.marks.isEmpty == true)
        mergeRemotely("pagos", repo)
        #expect(repo.sh("git fetch -q").ok)
        await store.refreshGitNow()
        #expect(await waitUntil { store.mergedBranches[project]?.marks == ["pagos": .merged] })
    }

    @Test("Con squash y la remota borrada queda sin comprobar, y la hoja de cierre dice lo mismo")
    func squash() async throws {
        let world = TestWorld(), repo = GitRepo()
        let (store, project) = try await setup(["pagos"], world: world, repo: repo)
        mergeRemotely("pagos", repo, squash: true, deletes: true)
        #expect(repo.sh("git fetch -q --prune").ok)
        await store.refreshGitNow()
        await store.refreshMergedBranches(project)
        #expect(store.mergedBranches[project]?.marks == ["pagos": .unverified])
        let review = try #require(await store.removalReview(branchId: branch("pagos", store).id))
        #expect(review.mergeSummary.hasPrefix("No pude comprobar"))
    }

    @Test("Un pedido que llega mientras se lee no se pierde")
    func overlappingReads() async throws {
        let world = TestWorld(), repo = GitRepo()
        let (store, project) = try await setup(["pagos"], world: world, repo: repo)
        await store.refreshGitNow()
        async let first: Void = store.refreshMergedBranches(project)
        async let second: Void = store.refreshMergedBranches(project)
        _ = await (first, second)
        #expect(store.mergedBranches[project]?.main == "main")
        #expect(store.mergedReads.isEmpty)
    }

    @Test("«Terminar rama…» abre la hoja de cierre y no borra nada; el resto de la tarjeta abre la rama")
    func finishButton() async throws {
        let world = TestWorld(), repo = GitRepo()
        let (store, project) = try await setup(["pagos"], world: world, repo: repo)
        #expect(repo.sh("git merge -q --no-ff pagos && git push -q 2>&1").ok)
        await store.refreshGitNow()
        await store.refreshMergedBranches(project)
        store.select(.project(project))
        let pagos = try branch("pagos", store)
        let resumen = try #require(store.project(project))
        let mouse = await OffscreenMouse(BranchCard(project: resumen, branch: pagos).environment(store),
                                         size: CGSize(width: 300, height: 130))
        try await mouse.click(CGPoint(x: 240, y: 98))
        #expect(store.pendingRemoval?.item == .branch(pagos.id) && store.pendingRemoval?.isWorktree == true)
        #expect(store.selection == .project(project))
        #expect(FileManager.default.fileExists(atPath: pagos.worktreePath ?? ""))
        #expect(repo.git.localBranches(repo.path).contains("pagos"))
        store.pendingRemoval = nil
        try await mouse.click(CGPoint(x: 100, y: 40))
        #expect(store.selection == .branch(pagos.id) && store.pendingRemoval == nil)
    }

    @Test("El Resumen con ramas mergeadas, sin comprobar y sin nada, y de cuándo es lo comparado")
    func screens() async throws {
        let world = TestWorld(), repo = GitRepo(name: "ecommerce"), defaults = SnapshotDefaults()
        let (store, project) = try await setup(["feature/checkout-en-un-paso", "fix/stock", "feature/envios", "mensajes"], world: world, repo: repo)
        #expect(repo.sh("git branch nueva").ok)
        mergeRemotely("feature/checkout-en-un-paso", repo)
        mergeRemotely("fix/stock", repo, squash: true, deletes: true)
        #expect(repo.sh("git fetch -q --prune && git merge -q --no-ff mensajes").ok)
        let messages = try branch("mensajes", store).worktreePath
        #expect(repo.sh("echo mas >> mensajes.txt", in: messages).ok)
        for file in ["FETCH_HEAD", "logs/refs/remotes/origin/main"] {
            try FileManager.default.setAttributes([.modificationDate: Snapshot.now.addingTimeInterval(-3 * 86_400)], ofItemAtPath: repo.path + "/.git/" + file)
        }
        store.select(.project(project))
        await store.refreshGitNow()
        await store.refreshMergedBranches(project)
        #expect(store.mergedBranches[project]?.marks == ["feature/checkout-en-un-paso": .merged, "fix/stock": .unverified, "mensajes": .mergedLocally])
        #expect(store.mergedBranches[project]?.isStale(now: Snapshot.now) == true)
        for (name, size) in [("merged-01-resumen", CGSize(width: 900, height: 620)), ("merged-02-resumen-1920", CGSize(width: 1840, height: 1000))] {
            let images = await Snapshot.render(NavigationStack { ProjectDetailView(projectId: project) }.environment(store), size: size, name: name,
                                               defaults: defaults.defaults, settle: 0.8)
            #expect(images.count == 2)
        }
        for (name, snapshot) in [("fix/stock", "merged-03-cierre-squash"), ("feature/envios", "merged-04-cierre-publicada")] {
            store.requestRemoval(.branch(try branch(name, store).id))
            let removal = try #require(store.pendingRemoval)
            let images = await Snapshot.render(WorktreeRemovalSheet(removal: removal).environment(store),
                                               size: CGSize(width: 640, height: 560), name: snapshot, defaults: defaults.defaults, settle: 0.8)
            #expect(images.count == 2)
        }
    }

    @Test("Lo que dice cada marca")
    func texts() {
        #expect(MergedMark(.merged, main: "develop").text == "Ya está en develop")
        #expect(MergedMark(.mergedLocally, main: "main").text == "Ya está en tu main, sin publicar")
        #expect(MergedMark(.unverified, main: "main").text == "No pude comprobar si está en main")
        // El menú se llama como la hoja que abre; sin worktree no hay hoja: solo la saca de Havebee.
        #expect(BranchMenu.removalTitle(Branch(name: "pagos", mode: .worktree)) == "Terminar rama…" && WorktreeRemovalSheet.title == "Terminar rama")
        #expect(BranchMenu.removalTitle(Branch(name: "main", mode: .main)) == "Quitar rama…")
    }
}
