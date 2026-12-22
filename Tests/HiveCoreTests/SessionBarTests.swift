import CoreGraphics
import Testing
@testable import HiveCore

@Suite("Qué entra en la barra de la sesión")
struct SessionBarTests {
    private let widths: [SessionBar.Item: CGFloat] = [
        .remote: 90, .site: 130, .commands: 110, .newSession: 160, .changes: 80, .history: 80, .context: 50, .status: 100,
    ]

    @Test("Si entran todos quedan todos; al achicar se van de a uno, primero los de menos uso")
    func order() {
        #expect(SessionBar.shown(widths, room: 800) == Set(SessionBar.Item.allCases))
        #expect(SessionBar.shown(widths, room: 799) == [.site, .commands, .newSession, .changes, .history, .context, .status])
        #expect(SessionBar.shown(widths, room: 709) == [.commands, .newSession, .changes, .history, .context, .status])
        #expect(SessionBar.shown(widths, room: 579) == [.newSession, .changes, .history, .context, .status])
        #expect(SessionBar.shown(widths, room: 469) == [.changes, .history, .context, .status])
        #expect(SessionBar.shown(widths, room: 309) == [.history, .context, .status])
        #expect(SessionBar.shown(widths, room: 229) == [.context, .status])
        #expect(SessionBar.shown(widths, room: 149) == [.status])
        #expect(SessionBar.shown(widths, room: 0).isEmpty)
    }

    @Test("Solo cuentan los que tiene la sesión, y el que está haciendo algo no se va")
    func present() {
        #expect(SessionBar.shown([.history: 80, .changes: 80], room: 200) == [.history, .changes])
        #expect(SessionBar.shown([:], room: -40).isEmpty)
        // Publicando la rama: el aviso y su ✕ quedan a la vista, y se va el siguiente.
        #expect(SessionBar.shown(widths, room: 750, keeping: [.remote]) == [.remote, .commands, .newSession, .changes, .history, .context, .status])
    }
}
