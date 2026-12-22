import Foundation
import HiveCore
@testable import HiveKit

/// Un proyecto con las sesiones que se piden, repartidas en ramas, para probar sus pestañas. Sin git: el
/// orden no lo necesita.
@MainActor
final class TabsWorld {
    let world = TestWorld()
    let store: AppStore
    let projectId: UUID
    private let folder = TempDir("hive-tabs")

    /// Cada rama con los nombres de sus sesiones. La primera es la de la carpeta principal.
    init(_ branches: [(name: String, sessions: [String])] = [("main", ["A", "B", "C"]), ("checkout", ["X", "Y"])]) throws {
        let folder = self.folder
        let list = branches.enumerated().map { index, branch in
            Branch(name: branch.name, mode: index == 0 ? .main : .worktree,
                   worktreePath: index == 0 ? nil : folder.subdir("tienda-\(index)").path,
                   sessions: branch.sessions.enumerated().map { i, name in
                       Session(name: name, kind: i % 2 == 0 ? .claude : .codex, createdAt: .reference, autoNamed: false)
                   })
        }
        let project = Project(name: "tienda", path: folder.subdir("tienda").path, branches: list, color: .green, icon: .initials)
        projectId = project.id
        try StateStore(file: world.paths.stateFile).save(HiveState(projects: [project], selection: .project(project.id),
                                                                   mainHeads: [project.id: branches[0].name]))
        store = world.makeStore()
    }

    var project: Project { store.project(projectId)! }
    /// Los títulos de las pestañas, en orden.
    var tabs: String { ProjectTabs.make(project).tabs.map(\.session.name).joined(separator: " ") }
    /// El árbol: las sesiones de cada rama, en orden.
    var tree: [String] { project.branches.map { $0.activeSessions.map(\.name).joined(separator: " ") } }

    func id(_ name: String) -> UUID { project.allSessions.first { $0.name == name }!.id }
    func branch(_ name: String) -> Branch { project.branches.first { $0.name == name }! }
}
