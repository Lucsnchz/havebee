import Foundation
import Testing
@testable import HiveCore

@Suite("El orden de las pestañas")
struct ProjectTabsTests {
    /// «main» con A, B y C, y «checkout» con X e Y.
    static func project(_ orders: [String: Double] = [:]) -> Project {
        func session(_ name: String) -> Session { Session(name: name, kind: .claude, createdAt: .reference, tabOrder: orders[name]) }
        return Project(name: "tienda", path: "/tienda", branches: [
            Branch(name: "main", mode: .main, sessions: ["A", "B", "C"].map(session)),
            Branch(name: "checkout", mode: .worktree, worktreePath: "/checkout", sessions: ["X", "Y"].map(session)),
        ])
    }

    static func names(_ project: Project) -> String { ProjectTabs.make(project).tabs.map(\.session.name).joined() }

    static func id(_ name: String, in project: Project) -> UUID { project.allSessions.first { $0.name == name }!.id }

    static func orders(_ project: Project) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: project.allSessions.compactMap { s in s.tabOrder.map { (s.name, $0) } })
    }

    func moving(_ project: Project, _ name: String, to index: Int) -> Project {
        ProjectTabs.moving(project, tab: Self.id(name, in: project), to: index)
    }

    @Test("Una pestaña va a cualquier lugar, también entre las de otra rama", arguments: [
        ("X", 0, "XABCY"), ("A", 4, "BCXYA"), ("Y", 1, "AYBCX"), ("B", 3, "ACXBY"), ("C", 99, "ABXYC"), ("Y", -3, "YABCX"),
    ])
    func moves(name: String, index: Int, expected: String) {
        let moved = moving(Self.project(), name, to: index)
        #expect(Self.names(moved) == expected)
        // Cada sesión sigue en su rama: cambia solo el lugar de la pestaña.
        #expect(moved.branches.map { $0.sessions.map(\.name).joined() } == ["ABC", "XY"])
    }

    @Test("Después de la primera vez, mover cambia solo el número de esa pestaña")
    func changesOnlyOne() {
        let first = moving(Self.project(), "X", to: 0)
        let second = moving(first, "C", to: 1)
        #expect(Self.names(second) == "XCABY")
        let changed = Self.orders(second).filter { Self.orders(first)[$0.key] != $0.value }
        #expect(Array(changed.keys) == ["C"])
        // Dejarla donde estaba no numera nada.
        let untouched = Self.project()
        #expect(moving(untouched, "B", to: 1) == untouched)
    }

    @Test("Una que todavía no tiene número toma el último más 1, y las demás quedan como estaban")
    func newOnes() {
        let project = Self.project(["A": 0.5, "B": 3, "X": 7])
        #expect(Self.names(project) == "ABXCY") // las que no tienen, al final y en el orden de las ramas
        #expect(ProjectTabs.nextOrder(in: project) == 8)
        let moved = moving(project, "B", to: 0)
        #expect(Self.names(moved) == "BAXCY")
        #expect(Self.orders(moved) == ["A": 0.5, "B": -0.5, "X": 7, "C": 8, "Y": 9])
        #expect(ProjectTabs.nextOrder(in: Self.project()) == nil)
    }

    @Test("Con dos números iguales, o sin lugar entre ellos, se numeran todas de nuevo")
    func renumbers() {
        let same = Self.project(["A": 1, "B": 1, "C": 1, "X": 2, "Y": 3])
        #expect(Self.names(same) == "ABCXY")
        let moved = moving(same, "Y", to: 1)
        #expect(Self.names(moved) == "AYBCX")
        #expect(Self.orders(moved) == ["A": 0, "Y": 1, "B": 2, "C": 3, "X": 4])
        let tight = Self.project(["A": 1, "B": 1.0.nextUp, "C": 2, "X": 3, "Y": 4])
        #expect(Self.names(moving(tight, "Y", to: 1)) == "AYBCX")
        // Mover muchas veces al mismo hueco no se queda sin lugar.
        var project = Self.project()
        for step in 0..<200 {
            let last = ProjectTabs.make(project).tabs.last!.session.name
            project = moving(project, last, to: 1)
            #expect(ProjectTabs.make(project).tabs[1].session.name == last, "vuelta \(step)")
        }
    }

    @Test("Los atajos y la pestaña de al lado siguen el orden de las pestañas")
    func navigation() {
        let project = moving(Self.project(), "X", to: 1) // AXBCY
        #expect(SessionNavigation.orderedSessions(in: project).map(\.name).joined() == "AXBCY")
        let a = Self.id("A", in: project), x = Self.id("X", in: project), y = Self.id("Y", in: project)
        #expect(SessionNavigation.adjacentSession(of: a, delta: 1, in: project) == x)
        #expect(project.neighborSession(of: a) == x)
        #expect(project.neighborSession(of: y) == Self.id("C", in: project))
    }

    @Test("Una archivada vuelve a su lugar al restaurarla, y una nueva no toma su número")
    func archived() {
        var project = moving(Self.project(), "Y", to: 0) // YABCX
        project.branches[1].sessions[0].archivedAt = .reference // X, la última
        #expect(Self.names(project) == "YABC")
        #expect(ProjectTabs.nextOrder(in: project).map { $0 > Self.orders(project)["X"]! } == true)
        project.branches[1].sessions[0].archivedAt = nil
        #expect(Self.names(project) == "YABCX")
    }

    @Test("Un estado guardado antes de que hubiera orden se lee igual")
    func oldState() throws {
        var session = Session(name: "A", kind: .claude, createdAt: .reference)
        #expect(try !String(decoding: JSONEncoder().encode(session), as: UTF8.self).contains("tabOrder"))
        #expect(try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session)) == session)
        session.tabOrder = 1.5
        #expect(try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session)) == session)
    }
}
