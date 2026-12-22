import AppKit
import Foundation
import SwiftTerm
import Testing
@testable import HiveKit

@MainActor
@Suite("Barra de desplazamiento de la terminal", .serialized)
struct TerminalScrollBarTests {
    @MainActor private final class Harness {
        let host = TerminalHostView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        let terminal: HiveTerminalView
        let window: NSWindow
        var bar: TerminalScrollBar { host.scrollBar }

        init(lines: Int = 400, theme: TerminalPreferences.Theme = .dark) {
            _ = NSApplication.shared
            terminal = HiveTerminalView(frame: host.bounds, scrollback: 5_000)
            TerminalTheme.apply(to: terminal)
            TerminalTheme.applyColors(theme == .dark ? .dark : .light, to: terminal)
            window = NSWindow(contentRect: host.bounds, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.show(terminal)
            host.layoutSubtreeIfNeeded()
            if lines > 0 { write(1...lines) }
        }

        func write(_ range: ClosedRange<Int>) {
            terminal.receive(Array(range.map { "renglón \($0): \(String(repeating: "texto ", count: 20))\r\n" }.joined().utf8)[...])
        }

        /// La vista que recibiría un clic en ese punto.
        func hit(_ x: CGFloat, _ y: CGFloat) -> NSView? { host.hitTest(NSPoint(x: x, y: y)) }
    }

    @Test("Aparece al acercar el puntero al borde, se queda mientras está cerca y después se va")
    func pointer() async throws {
        let h = Harness()
        #expect(h.bar.isHidden)
        h.bar.pointerIsNear = true
        #expect(!h.bar.isHidden && h.bar.alphaValue == 1)
        // El clic en el borde, también sobre el margen, le llega a la barra; más adentro, a la terminal.
        #expect(h.hit(637, 160) === h.bar)
        #expect(h.hit(500, 160) !== h.bar)
        try await Task.sleep(nanoseconds: 1_800_000_000)
        #expect(!h.bar.isHidden, "con el puntero cerca no se va sola")
        h.bar.pointerIsNear = false
        #expect(await waitUntil { h.bar.isHidden })
        #expect(h.hit(637, 160) !== h.bar)
        h.window.close()
    }

    @Test("Moverse con la rueda la deja ver un momento")
    func scrolling() async {
        let h = Harness()
        h.terminal.scrollUp(lines: 10)
        #expect(!h.bar.isHidden)
        #expect(await waitUntil { h.bar.isHidden })
        h.window.close()
    }

    /// Lo que imprime un agente trabajando, sin que toques nada.
    enum Work: String, CaseIterable {
        /// El indicador «Pensando…»: un renglón que se redibuja en un bloque sincronizado.
        case spinner
        /// Salida común, que corre los renglones.
        case output

        func bytes(_ step: Int) -> [UInt8] {
            switch self {
            case .spinner: Array("\u{1B}[?2026h\r\u{1B}[2KPensando \(step)…\u{1B}[?2026l".utf8)
            case .output: Array("paso \(step)\r\n".utf8)
            }
        }
    }

    @Test("Mientras un agente trabaja sigue escondida, estés al final o leyendo más arriba", arguments: Work.allCases, [false, true])
    func working(work: Work, readingAbove: Bool) async throws {
        let h = Harness()
        defer { h.window.close() }
        if readingAbove { h.terminal.scrollUp(lines: 100) }
        #expect(await waitUntil { h.bar.isHidden })
        var shown = 0
        for step in 1...10 {
            h.terminal.receive(work.bytes(step)[...])
            // En pantalla, SwiftTerm avisa esto en cada cuadro que corre renglones.
            if work == .output { h.terminal.scrolled(source: h.terminal, position: h.terminal.scrollPosition) }
            try await Task.sleep(nanoseconds: 30_000_000)
            if !h.bar.isHidden { shown += 1 }
        }
        #expect(shown == 0, "se vio en \(shown) de 10 cuadros")
        // En cuanto movés la rueda, aparece.
        h.terminal.handleScrollWheel(WheelEvent(1))
        #expect(!h.bar.isHidden)
    }

    @Test("Aparece con lo que hacés vos: el trackpad, Re Pág y volver al final")
    func byHand() async throws {
        let h = Harness()
        defer { h.window.close() }
        func hides() async -> Bool { await waitUntil { h.bar.isHidden } }
        // El trackpad lo mueve SwiftTerm; la barra acompaña el gesto.
        #expect(!h.terminal.handleScrollWheel(WheelEvent(2, precise: true, phase: .changed)))
        #expect(!h.bar.isHidden)
        #expect(await hides())
        // Dos veces: la segunda no sale del final.
        for _ in 0..<2 {
            let before = h.terminal.scrollPosition
            h.terminal.processKeyEvent(try #require(Self.pageUp(in: h.window)))
            #expect(h.terminal.scrollPosition < before && !h.bar.isHidden)
            #expect(await hides())
        }
        h.terminal.scroll(toPosition: 1)
        #expect(!h.bar.isHidden)
        #expect(await hides())
        // Con un programa que toma el mouse, la rueda es suya.
        h.terminal.receive(Array("\u{1B}[?1000h".utf8)[...])
        h.terminal.handleScrollWheel(WheelEvent(2, precise: true, phase: .changed))
        #expect(h.bar.isHidden)
    }

    private static func pageUp(in window: NSWindow) -> NSEvent? {
        let key = String(UnicodeScalar(UInt16(NSPageUpFunctionKey))!)
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .function, timestamp: 0, windowNumber: window.windowNumber,
                                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0x74)
    }

    @Test("Se agarra con el mouse y sigue al puntero; tocar arriba o abajo avanza una pantalla")
    func drag() throws {
        let h = Harness()
        let window = h.window
        func mouse(_ type: NSEvent.EventType, _ y: CGFloat) throws {
            let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: 634, y: y), modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: h.bar.mouseDown(with: event)
            case .leftMouseDragged: h.bar.mouseDragged(with: event)
            default: h.bar.mouseUp(with: event)
            }
        }
        h.terminal.scroll(toPosition: 0.5)
        h.bar.pointerIsNear = true
        // El tirador está en la mitad (320 puntos de alto, el origen abajo). Se lleva 70 puntos arriba, de 280 libres.
        try mouse(.leftMouseDown, 160)
        try mouse(.leftMouseDragged, 200)
        try mouse(.leftMouseDragged, 230)
        #expect(abs(h.terminal.scrollPosition - 0.25) < 0.01, "quedó en \(h.terminal.scrollPosition)")
        // Pasarse del borde es ir hasta arriba de todo.
        try mouse(.leftMouseDragged, 900)
        #expect(h.terminal.scrollPosition == 0)
        try mouse(.leftMouseUp, 900)
        let page = h.terminal.scrollPosition
        try mouse(.leftMouseDown, 20)
        try mouse(.leftMouseUp, 20)
        #expect(h.terminal.scrollPosition > page && h.terminal.scrollPosition < 0.1)
        // Ya soltó: mover el puntero no arrastra nada.
        let after = h.terminal.scrollPosition
        try mouse(.leftMouseDragged, 160)
        #expect(h.terminal.scrollPosition == after)
        window.close()
    }

    @Test("La salida nueva la acomoda: seguís leyendo lo mismo y el tirador se achica")
    func output() throws {
        let h = Harness(lines: 30)
        h.terminal.scroll(toPosition: 0.5)
        h.bar.pointerIsNear = true
        let before = try #require(h.bar.knob)
        h.write(31...60)
        let after = try #require(h.bar.knob)
        #expect(after.length < before.length && after.position(at: after.top) < 0.4)
        h.window.close()
    }

    @Test("Sin nada para desplazar no aparece, y aparece sola si llega salida con el puntero ahí")
    func nothingToScroll() {
        let h = Harness(lines: 0)
        h.bar.pointerIsNear = true
        #expect(h.bar.isHidden)
        h.write(1...400)
        #expect(!h.bar.isHidden)
        // Un programa a pantalla completa (vim, htop) no tiene scroll.
        h.terminal.receive(Array("\u{1B}[?1049h".utf8)[...])
        #expect(h.bar.isHidden)
        h.window.close()
    }

    @Test("No le saca ancho al texto, y no queda doble con la de SwiftTerm")
    func noExtraWidth() {
        let h = Harness()
        let columns = h.terminal.terminalDimensions.cols
        h.bar.pointerIsNear = true
        h.host.needsLayout = true
        h.host.layoutSubtreeIfNeeded()
        #expect(h.terminal.terminalDimensions.cols == columns)
        // Si SwiftTerm le cambia el nombre a su barra, esto avisa.
        let plain = TerminalView(frame: h.host.bounds)
        #expect(plain.subviews.contains { $0.identifier == HiveTerminalView.builtInScrollIndicator })
        #expect(!h.terminal.subviews.contains { $0.identifier == HiveTerminalView.builtInScrollIndicator })
        h.window.close()
    }

    @Test("Se dibuja pegada al borde, en oscuro y en claro", arguments: [TerminalPreferences.Theme.dark, .light])
    func draws(theme: TerminalPreferences.Theme) async throws {
        let h = Harness(theme: theme)
        h.terminal.scroll(toPosition: 0.5)
        h.bar.pointerIsNear = true
        try await Task.sleep(nanoseconds: 200_000_000)
        let rep = try #require(Snapshot.bitmap(for: h.host))
        h.host.cacheDisplay(in: h.host.bounds, to: rep)
        if let dir = ProcessInfo.processInfo.environment["HIVE_SNAPSHOTS"], let png = rep.representation(using: .png, properties: [:]) {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("barra-terminal-\(theme.rawValue).png"))
        }
        let scale = CGFloat(rep.pixelsWide) / h.host.bounds.width
        func color(_ y: CGFloat) -> NSColor? {
            rep.colorAt(x: Int(633 * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)
        }
        // La mitad de la altura tiene la barra; la punta de arriba, el fondo.
        let (knob, empty) = (try #require(color(160)), try #require(color(12)))
        #expect(abs(knob.brightnessComponent - empty.brightnessComponent) > 0.15)
        h.window.close()
    }
}
