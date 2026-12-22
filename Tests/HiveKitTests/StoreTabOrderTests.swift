import Foundation
import HiveCore
import Testing
@testable import HiveKit

@MainActor
@Suite("Store: el orden de las pestañas")
struct StoreTabOrderTests {
    @Test("Mover una pestaña se guarda, y ⌘1…⌘9 y ⇧⌘] siguen el orden nuevo")
    func move() throws {
        let w = try TabsWorld()
        w.store.moveTab(w.id("X"), to: 0)
        #expect(w.tabs == "X A B C Y")
        HiveNavigator.goToTab(w.store, index: 0)
        #expect(w.store.selection == .session(w.id("X")))
        HiveNavigator.goToAdjacentSession(w.store, delta: 1)
        #expect(w.store.selection == .session(w.id("A")))
        let reopened = w.world.makeStore()
        #expect(ProjectTabs.make(try #require(reopened.project(w.projectId))).tabs.map(\.session.name) == ["X", "A", "B", "C", "Y"])
    }

    @Test("Una sesión nueva queda última aunque su rama no lo sea; si nunca ordenaste, va en su rama")
    func newSession() throws {
        let w = try TabsWorld()
        w.store.requestNewSession(branchId: w.branch("main").id, kind: .shell)
        #expect(w.tabs == "A B C Terminal 1 X Y")
        w.store.moveTab(w.id("Y"), to: 0)
        w.store.requestNewSession(branchId: w.branch("main").id, kind: .shell)
        #expect(w.tabs == "Y A B C Terminal 1 X Terminal 2")
    }

    @Test("Al archivar la pestaña abierta se pasa a la de al lado, aunque sea de otra rama, y al restaurarla vuelve a su lugar")
    func archive() throws {
        let w = try TabsWorld()
        w.store.moveTab(w.id("X"), to: 1) // A X B C Y
        let a = w.id("A")
        w.store.select(.session(a))
        w.store.archive(a)
        #expect(w.store.selection == .session(w.id("X")))
        w.store.unarchive(a)
        #expect(w.tabs == "A X B C Y")
    }

    @Test("Archivar, ordenar por primera vez y deshacer: vuelve a su lugar, y una sesión nueva sigue quedando última")
    func archiveBeforeOrdering() throws {
        let w = try TabsWorld()
        w.store.archive(w.id("B"))
        w.store.moveTab(w.id("Y"), to: 0)
        #expect(w.tabs == "Y A C X")
        w.store.performUndo()
        #expect(w.tabs == "Y A B C X")
        w.store.requestNewSession(branchId: w.branch("main").id, kind: .shell)
        #expect(w.tabs == "Y A B C X Terminal 1")
        // Una que llegó sin número, de otra computadora con la versión anterior.
        w.store.projects.updateBranch(w.branch("checkout").id) { $0.sessions.append(Session(name: "Z", kind: .claude)) }
        #expect(w.tabs == "Y A B C X Terminal 1 Z")
        w.store.requestNewSession(branchId: w.branch("main").id, kind: .shell)
        #expect(w.tabs == "Y A B C X Terminal 1 Z Terminal 2")
    }

    @Test("El árbol y las pestañas se siguen, y volver al orden por rama se puede deshacer")
    func tree() throws {
        let w = try TabsWorld()
        #expect(!w.store.canResetTabOrder(w.project))
        w.store.moveTab(w.id("X"), to: 0)
        w.store.moveTab(w.id("C"), to: 1)
        #expect(w.tabs == "X C A B Y" && w.tree == ["C A B", "X Y"])
        w.store.moveSessions(in: w.branch("main").id, from: [2], to: 0)
        #expect(w.tabs == "X B C A Y" && w.tree == ["B C A", "X Y"])
        w.store.move(.session(w.id("Y")), by: -1)
        #expect(w.tabs == "Y X B C A")

        #expect(w.store.canResetTabOrder(w.project))
        w.store.resetTabOrder(w.projectId)
        #expect(w.tabs == "B C A Y X" && !w.store.canResetTabOrder(w.project))
        w.store.performUndo()
        #expect(w.tabs == "Y X B C A")
    }
}
