import Foundation
import Testing
@testable import HiveCore

@Suite("Dos sesiones, una al lado de la otra")
struct SessionPairTests {
    private static func session(_ name: String, used: TimeInterval = 0) -> Session {
        Session(name: name, kind: .claude, createdAt: .reference, lastActivityAt: .reference.addingTimeInterval(used))
    }

    private static func project(_ branches: [[Session]]) -> Project {
        Project(name: "tienda", path: "/tienda", branches: branches.enumerated().map {
            Branch(name: "rama-\($0.offset)", mode: $0.offset == 0 ? .main : .worktree, sessions: $0.element)
        })
    }

    @Test("Cada una tiene su lado, y otra ocupa el lugar de la que se reemplaza")
    func sides() {
        let a = UUID(), b = UUID(), c = UUID()
        let pair = SessionPair(left: a, right: b)
        #expect(pair.side(of: a) == .left && pair.side(of: b) == .right && pair.side(of: c) == nil)
        #expect(pair[.left] == a && pair[.right] == b)
        #expect(pair.other(than: a) == b && pair.other(than: b) == a && pair.other(than: c) == nil)
        #expect(pair.contains(a) && !pair.contains(c))
        #expect(pair.replacing(a, with: c) == SessionPair(left: c, right: b))
        #expect(pair.replacing(b, with: c) == SessionPair(left: a, right: c))
    }

    @Test("Van juntas las de un mismo proyecto, también de ramas distintas; no las archivadas ni las que están en otra computadora")
    func whichCanPair() {
        var archived = Self.session("archivada"), away = Self.session("pasada"), elsewhere = Self.session("de la otra")
        archived.archivedAt = .reference
        away.sentAway = SentAway(package: UUID(), at: .reference)
        elsewhere.elsewhere = "otra-mac"
        let a = Self.session("a"), b = Self.session("b")
        let project = Self.project([[a, archived, away], [b, elsewhere]])
        #expect(project.canShow(SessionPair(left: a.id, right: b.id)))
        #expect(!project.canShow(SessionPair(left: a.id, right: a.id)))
        for other in [archived, away, elsewhere] {
            #expect(!project.canShowBeside(other.id) && !project.canShow(SessionPair(left: a.id, right: other.id)), "\(other.name)")
        }
        #expect(!project.canShow(SessionPair(left: a.id, right: UUID())))
    }

    @Test("Sin elegir cuál, va la otra que usaste último")
    func lastUsed() {
        let open = Self.session("abierta", used: 100), old = Self.session("vieja", used: 1), recent = Self.session("reciente", used: 50)
        var archived = Self.session("archivada", used: 90)
        archived.archivedAt = .reference
        #expect(Self.project([[old, open], [recent, archived]]).sessionToShowBeside(open.id) == recent.id)
        #expect(Self.project([[open, archived]]).sessionToShowBeside(open.id) == nil)
    }

    @Test("El ancho se reparte según el divisor y ningún panel baja de 420; si no entran, no hay dos")
    func widths() throws {
        let half = try #require(PaneSplit(width: 1209, fraction: 0.5))
        #expect(half.left == 600 && half.right == 600)
        let most = try #require(PaneSplit(width: 1209, fraction: 0.9))
        #expect(most.left == 780 && most.right == 420)
        let least = try #require(PaneSplit(width: 1209, fraction: -3))
        #expect(least.left == 420 && least.right == 780)
        #expect(PaneSplit(width: 849, fraction: 0.5) == PaneSplit(width: 849, fraction: 0.8))
        #expect(PaneSplit(width: 848, fraction: 0.5) == nil && PaneSplit(width: 0, fraction: 0.5) == nil)
        // Lo que se guarda es la parte que le toca: la ventana puede cambiar de ancho.
        let moved = half.fraction(movedBy: 60)
        #expect(moved == 0.55 && PaneSplit(width: 1809, fraction: moved)?.left == 990)
        #expect(half.fraction(movedBy: 5000) == 0.65 && half.fraction(movedBy: -5000) == 0.35)
    }
}
