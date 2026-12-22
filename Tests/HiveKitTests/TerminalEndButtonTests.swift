import AppKit
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
@Suite("Terminal: «Ir al final»", .serialized)
struct TerminalEndButtonTests {
    @MainActor private final class Panel {
        let terminal: HiveTerminalView
        let window: NSWindow
        let host: NSView

        init(size: CGSize = CGSize(width: 760, height: 360), dark: Bool = true, agent: Bool = false) {
            _ = NSApplication.shared
            let terminal = HiveTerminalView(frame: NSRect(origin: .zero, size: size), scrollback: 2_000)
            self.terminal = terminal
            terminal.preservesScrollbackOnClear = agent
            TerminalTheme.apply(to: terminal)
            TerminalTheme.applyColors(dark ? .dark : .light, to: terminal)
            // Sin borde y fuera de la pantalla: recibe clics sin aparecerle a nadie.
            window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -9000, y: -9000), size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host = NSHostingView(rootView: TerminalContainer(terminal: terminal)
                .overlay(alignment: .bottomTrailing) { TerminalEndButton(terminal: terminal) }
                .environment(\.colorScheme, dark ? .dark : .light))
            window.contentView = host
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
        }

        func write(_ text: String) { terminal.receive(Array(text.utf8)[...]) }
        func lines(_ range: ClosedRange<Int>) { write(range.map { "renglón \($0): \(String(repeating: "texto ", count: 8))\r\n" }.joined()) }
        func settle() async { try? await Task.sleep(nanoseconds: 400_000_000) }

        func click(_ point: NSPoint) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
        }

        func snapshot(_ name: String) throws {
            guard let dir = ProcessInfo.processInfo.environment["HIVE_SNAPSHOTS"] else { return }
            let rep = try #require(Snapshot.bitmap(for: host))
            host.cacheDisplay(in: host.bounds, to: rep)
            // El fondo de la terminal es de su layer, que no sale en la captura: se pinta debajo.
            let drawing = try #require(NSGraphicsContext(bitmapImageRep: rep)).cgContext
            drawing.setBlendMode(.destinationOver)
            drawing.setFillColor(terminal.nativeBackgroundColor.cgColor)
            drawing.fill(CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    @Test("Aparece solo si subiste, y dice si llegó algo nuevo desde entonces")
    func reading() {
        let panel = Panel()
        defer { panel.window.close() }
        let reading = panel.terminal.reading
        panel.lines(1...200)
        #expect(!reading.isAway && !reading.hasNewOutput)
        panel.terminal.scrollUp(lines: 30)
        #expect(reading.isAway && !reading.hasNewOutput)
        panel.lines(201...203)
        #expect(reading.isAway && reading.hasNewOutput)
        // Al volver abajo se va, y la próxima vez que subas arranca de cero.
        panel.terminal.scroll(toPosition: 1)
        #expect(!reading.isAway && !reading.hasNewOutput)
        panel.terminal.scrollUp(lines: 5)
        #expect(reading.isAway && !reading.hasNewOutput)
        // Borrar la pantalla deja la terminal sin nada para subir.
        panel.write("\u{1B}[3J\u{1B}[H\u{1B}[2J")
        #expect(!reading.isAway)
    }

    @Test("Un agente que redibuja «Pensando…» no es salida nueva; sus renglones sí", arguments: [false, true])
    func spinner(agent: Bool) {
        let panel = Panel(agent: agent)
        defer { panel.window.close() }
        panel.lines(1...200)
        panel.terminal.scrollUp(lines: 30)
        for step in 1...20 { panel.write("\u{1B}[?2026h\r\u{1B}[2KPensando \(step)…\u{1B}[?2026l") }
        #expect(panel.terminal.reading.isAway && !panel.terminal.reading.hasNewOutput)
        panel.write("\r\u{1B}[2KListo\r\nPensando…")
        #expect(panel.terminal.reading.hasNewOutput)
    }

    @Test("Con el scroll lleno también avisa")
    func fullScrollback() {
        let panel = Panel()
        defer { panel.window.close() }
        panel.lines(1...2_500)
        panel.terminal.scrollUp(lines: 100)
        panel.lines(2_501...2_501)
        #expect(panel.terminal.reading.isAway && panel.terminal.reading.hasNewOutput)
    }

    @Test("En la pantalla alternativa (vim, htop) no aparece, y al salir vuelve a donde estabas")
    func alternateScreen() {
        let panel = Panel()
        defer { panel.window.close() }
        panel.lines(1...200)
        panel.terminal.scrollUp(lines: 30)
        panel.write("\u{1B}[?1049h")
        #expect(!panel.terminal.reading.isAway)
        panel.write("\u{1B}[?1049l")
        #expect(panel.terminal.reading.isAway == panel.terminal.isScrolledUp)
    }

    @Test("«Limpiar» lo saca aunque no llegue más salida, como en un shell que ya terminó")
    func clear() {
        let panel = Panel()
        defer { panel.window.close() }
        panel.lines(1...200)
        panel.terminal.scrollUp(lines: 30)
        #expect(panel.terminal.reading.isAway)
        panel.terminal.clearTerminal(nil)
        #expect(!panel.terminal.isScrolledUp && !panel.terminal.reading.isAway)
        // Si igual quedara a la vista estando al final, tocarlo lo saca.
        panel.terminal.reading.update(isAway: true)
        panel.terminal.scrollToEnd()
        #expect(!panel.terminal.reading.isAway)
    }

    @Test("Está abajo a la derecha, sin pisar la barra de desplazamiento; el clic lleva al final")
    func click() async throws {
        await SharedMouse.take()
        defer { SharedMouse.release() }
        let panel = Panel()
        defer { panel.window.close() }
        panel.lines(1...200)
        let corner = NSPoint(x: 760 - TerminalScrollBar.width - 8 - 40, y: 12 + 14)
        let terminalHit = panel.host.hitTest(corner)
        panel.terminal.scrollUp(lines: 30)
        await panel.settle()
        #expect(panel.host.hitTest(corner) !== terminalHit, "no se ve el botón")
        // El borde sigue siendo de la barra.
        let bar = try #require((panel.terminal.superview as? TerminalHostView)?.scrollBar)
        bar.pointerIsNear = true
        #expect(panel.host.hitTest(NSPoint(x: 757, y: 26)) === bar)
        try panel.click(corner)
        #expect(await waitUntil { !panel.terminal.isScrolledUp })
        #expect(!panel.terminal.reading.isAway)
        #expect(TerminalEndButton.text(hasNewOutput: false) == "Ir al final")
        #expect(TerminalEndButton.text(hasNewOutput: true) == "Hay salida nueva")
    }

    @Test("Capturas, en oscuro, en claro y a 1920 de ancho")
    func snapshots() async throws {
        for (name, size, dark) in [("oscuro", CGSize(width: 760, height: 360), true), ("claro", CGSize(width: 760, height: 360), false),
                                   ("1920", CGSize(width: 1660, height: 900), true)] {
            let panel = Panel(size: size, dark: dark)
            panel.lines(1...200)
            panel.terminal.scrollUp(lines: 30)
            await panel.settle()
            try panel.snapshot("ir-al-final-\(name)")
            panel.lines(201...202)
            await panel.settle()
            #expect(panel.terminal.reading.hasNewOutput)
            try panel.snapshot("ir-al-final-nueva-\(name)")
            panel.window.close()
        }
    }
}
