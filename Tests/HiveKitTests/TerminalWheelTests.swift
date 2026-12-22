import AppKit
import Foundation
import SwiftUI
import Testing
@testable import HiveKit

/// Un evento de scroll dirigido a una ventana del test. `NSEvent` no se puede crear con estos datos y una
/// ventana, así que los contesta esta subclase; no sale del proceso.
private final class WheelEvent: NSEvent {
    private let point: NSPoint
    private weak var target: NSWindow?
    private let delta: CGFloat
    private let flags: NSEvent.ModifierFlags
    private let precise: Bool
    private let gesture: NSEvent.Phase

    init(_ delta: CGFloat, at point: NSPoint = .zero, in window: NSWindow? = nil, flags: NSEvent.ModifierFlags = [],
         precise: Bool = false, phase: NSEvent.Phase = []) {
        self.delta = delta
        self.point = point
        target = window
        self.flags = flags
        self.precise = precise
        gesture = phase
        super.init()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var type: NSEvent.EventType { .scrollWheel }
    override var window: NSWindow? { target }
    override var windowNumber: Int { target?.windowNumber ?? 0 }
    override var locationInWindow: NSPoint { point }
    override var modifierFlags: NSEvent.ModifierFlags { flags }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
    override var scrollingDeltaY: CGFloat { delta }
    override var scrollingDeltaX: CGFloat { 0 }
    override var deltaY: CGFloat { delta }
    override var hasPreciseScrollingDeltas: Bool { precise }
    override var isDirectionInvertedFromDevice: Bool { false }
    override var phase: NSEvent.Phase { gesture }
    override var momentumPhase: NSEvent.Phase { [] }
}

@MainActor
@Suite("Rueda del mouse en la terminal", .serialized)
struct TerminalWheelTests {
    /// Una terminal con 1000 renglones, parada al final, y sus propios ajustes.
    private final class Harness {
        let suite = "hive-wheel-\(UUID().uuidString)"
        let defaults: UserDefaults
        let view: HiveTerminalView
        let lines = 1000

        @MainActor init() {
            _ = NSApplication.shared
            defaults = UserDefaults(suiteName: suite)!
            view = HiveTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300), scrollback: 5_000)
            TerminalTheme.apply(to: view, defaults: defaults)
            view.receive(Array((1...lines).map { "renglón \($0)" }.joined(separator: "\r\n").utf8)[...])
        }

        deinit { defaults.removePersistentDomain(forName: suite) }

        /// Renglones que quedan por debajo de lo que se ve.
        @MainActor var fromBottom: Int {
            let hidden = Double(lines - view.terminalDimensions.rows)
            return Int((hidden * (1 - view.scrollPosition)).rounded())
        }
    }

    @Test("Un paso de la rueda avanza tres renglones, también uno lento")
    func threeLines() {
        let h = Harness()
        #expect(h.fromBottom == 0)
        #expect(h.view.handleScrollWheel(WheelEvent(1)))
        #expect(h.fromBottom == 3)
        // macOS informa 0,1 en un paso lento.
        #expect(h.view.handleScrollWheel(WheelEvent(0.1)))
        #expect(h.fromBottom == 6)
        #expect(h.view.handleScrollWheel(WheelEvent(4)))
        #expect(h.fromBottom == 18)
        #expect(h.view.handleScrollWheel(WheelEvent(-0.1)))
        #expect(h.fromBottom == 15)
    }

    @Test("La velocidad se cambia en los ajustes y vale al instante")
    func speedPreference() async {
        let h = Harness()
        h.defaults.set(8, forKey: TerminalPreferences.wheelSpeedKey)
        #expect(await waitUntil { h.view.appliedPreferences?.wheelSpeed == 8 })
        h.view.handleScrollWheel(WheelEvent(0.1))
        #expect(h.fromBottom == 8)
        // Un valor imposible queda dentro del rango.
        h.defaults.set(0, forKey: TerminalPreferences.wheelSpeedKey)
        #expect(TerminalPreferences.read(h.defaults).wheelSpeed == 1)
        h.defaults.set(500, forKey: TerminalPreferences.wheelSpeedKey)
        #expect(TerminalPreferences.read(h.defaults).wheelSpeed == 10)
    }

    @Test("El trackpad queda igual: tiene fases de gesto o manda píxeles")
    func trackpad() {
        let h = Harness()
        #expect(!h.view.handleScrollWheel(WheelEvent(1, phase: .changed)))
        #expect(!h.view.handleScrollWheel(WheelEvent(40, precise: true, phase: .changed)))
        #expect(!h.view.handleScrollWheel(WheelEvent(40, precise: true)))
        #expect(!h.view.handleScrollWheel(WheelEvent(0)))
        #expect(h.fromBottom == 0)
        // Lo que sigue lo hace SwiftTerm, con su velocidad de siempre.
        h.view.handleScrollWheel(WheelEvent(1))
        #expect(h.view.scrollSensitivity == 1)
    }

    @Test("Con un programa que toma el mouse no cambia nada; con ⌥, la rueda mueve la terminal")
    func mouseMode() {
        let h = Harness()
        var sent: [UInt8] = []
        h.view.onProcessInput = { sent += $0 }
        h.view.receive(Array("\u{1B}[?1000h\u{1B}[?1006h".utf8)[...])
        #expect(h.view.currentMouseMode != .off)
        #expect(!h.view.handleScrollWheel(WheelEvent(1)))
        #expect(h.fromBottom == 0 && sent.isEmpty)
        #expect(h.view.handleScrollWheel(WheelEvent(1, flags: .option)))
        #expect(h.fromBottom == 3 && sent.isEmpty)
    }

    @Test("La rueda le llega a la terminal que está debajo del puntero, y no a lo que la tapa")
    func underPointer() throws {
        let h = Harness()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: VStack(spacing: 0) {
            Text("Barra").frame(height: 60)
            TerminalContainer(terminal: h.view)
        })
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // La terminal ocupa lo de abajo: desde arriba, los primeros 60 puntos son la barra.
        let inside = NSPoint(x: 300, y: 150)
        #expect(TerminalWheelMonitor.terminal(at: inside, in: window) === h.view)
        #expect(TerminalWheelMonitor.terminal(at: NSPoint(x: 300, y: 385), in: window) == nil)
        // El camino completo: el evento entra por la app, como los de verdad.
        NSApp.sendEvent(WheelEvent(0.1, at: inside, in: window))
        #expect(h.fromBottom == 3)
    }
}
