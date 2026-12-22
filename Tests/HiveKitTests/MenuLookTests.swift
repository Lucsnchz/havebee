import AppKit
import HiveCore
import Testing
@testable import havebee_menu

@MainActor
@Suite("El ícono de la barra de menú")
struct MenuLookTests {
    private final class Target: NSObject {
        @objc func open() {}
        @objc func cut() {}
    }

    private func work(_ name: String, _ state: GuardedWork.State) -> GuardedWork { GuardedWork(id: UUID(), name: name, state: state) }

    @Test("Dice cuántos trabajan y cuántos te esperan, y nada de más")
    func title() throws {
        let hand = "\u{FFFC}"
        #expect(MenuLook.title([work("a", .working), work("b", .working)]).string == " 2")
        #expect(MenuLook.title([work("a", .working), work("b", .waiting)]).string == " 1 \(hand)1")
        #expect(MenuLook.title([work("b", .waiting)]).string == " \(hand)1")
        #expect(MenuLook.icon?.isTemplate == true)
        // Para mirarlo sin ponerlo en la barra.
        guard let folder = ProcessInfo.processInfo.environment["HIVE_SNAPSHOTS"] else { return }
        let button = NSButton(title: "", target: nil, action: nil)
        button.isBordered = false
        button.image = MenuLook.icon
        button.imagePosition = .imageLeading
        button.attributedTitle = MenuLook.title([work("a", .working), work("c", .working), work("b", .waiting)])
        button.frame = NSRect(origin: .zero, size: NSSize(width: button.fittingSize.width + 12, height: 24))
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(button.frame.width) * 4, pixelsHigh: 96, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = button.frame.size
        button.cacheDisplay(in: button.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("icono-menu.png"))
    }

    @Test("El menú pone primero lo que te espera, y desde ahí se abre Havebee o se corta todo")
    func menu() {
        let target = Target()
        let menu = MenuLook.menu([work("Deploy", .working), work("Stock", .waiting)], target: target, open: #selector(Target.open), cut: #selector(Target.cut))
        #expect(menu.items.map(\.title) == ["1 trabajando · 1 te espera", "", "Stock: te espera", "Deploy: trabajando", "", "Abrir Havebee", "Cortar todo…"])
        #expect(menu.items[2].action == #selector(Target.open) && menu.items[5].action == #selector(Target.open) && menu.items[6].action == #selector(Target.cut))
        let many = MenuLook.menu((0..<15).map { work("s\($0)", .working) }, target: target, open: #selector(Target.open), cut: #selector(Target.cut))
        #expect(many.items.contains { $0.title == "y 3 más" })
    }

    @Test("Sin saber de quién es, o si ya hay uno, no se abre")
    func opens() throws {
        #expect(MenuApp(["havebee-menu"], environment: [:]) == nil)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = MenuApp(["havebee-menu", folder.path, ""], environment: ["HAVEBEE_MENU_HIDDEN": "1"])
        #expect(first != nil && MenuApp(["havebee-menu", folder.path, ""], environment: ["HAVEBEE_MENU_HIDDEN": "1"]) == nil)
        withExtendedLifetime(first) {}
    }
}
