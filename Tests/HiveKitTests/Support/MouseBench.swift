import AppKit
import Testing
@testable import HiveKit

/// Ventana fuera de la pantalla que se comporta como la que estás usando.
final class ActiveWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// La rueda y los otros botones del mouse sobre la ventana de un test. Los de verdad salen de un CGEvent, que no
/// deja elegir la ventana.
final class MouseEvent: NSEvent {
    var kind = NSEvent.EventType.scrollWheel
    var target: NSWindow?
    var point = NSPoint.zero
    var button = 0
    var delta = CGSize.zero
    var precise = false
    var gesture: NSEvent.Phase = []
    var momentum: NSEvent.Phase = []

    override var type: NSEvent.EventType { kind }
    override var buttonNumber: Int { button }
    override var clickCount: Int { 1 }
    override var eventNumber: Int { 0 }
    override var pressure: Float { 1 }
    override var window: NSWindow? { target }
    override var windowNumber: Int { target?.windowNumber ?? 0 }
    override var locationInWindow: NSPoint { point }
    override var scrollingDeltaX: CGFloat { delta.width }
    override var scrollingDeltaY: CGFloat { delta.height }
    override var hasPreciseScrollingDeltas: Bool { precise }
    override var phase: NSEvent.Phase { gesture }
    override var momentumPhase: NSEvent.Phase { momentum }
}

/// Una vista en una ventana, y un mouse que solo existe para ella: los eventos van directo a la ventana del test.
@MainActor
protocol MouseBench: AnyObject {
    var window: NSWindow { get }
    var host: NSView { get }
}

extension MouseBench {
    func pause(_ milliseconds: Int = 60) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    /// Con HIVE_SNAPSHOTS guarda cómo se ve ahora, en claro y en oscuro.
    func picture(_ name: String) async throws {
        guard let folder = ProcessInfo.processInfo.environment["HIVE_SNAPSHOTS"] else { return }
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, ""), (.aqua, "-claro")] {
            window.appearance = NSAppearance(named: appearance)
            try await pause(150)
            let rep = try #require(Snapshot.bitmap(for: host))
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)\(suffix).png"))
        }
        window.appearance = nil
    }

    func mouse(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1) throws {
        window.sendEvent(try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)))
    }

    /// Pasa el puntero por encima (el sistema se lo avisa a la vista, no a la ventana).
    func hover(_ point: NSPoint) async throws {
        for area in host.trackingAreas {
            host.mouseEntered(with: try #require(NSEvent.enterExitEvent(
                with: .mouseEntered, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil)))
        }
        try await move(point)
    }

    /// Mueve el puntero sin volver a entrar: así se entera de que salió lo que quedó atrás.
    func move(_ point: NSPoint) async throws {
        host.mouseMoved(with: try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        try await pause()
    }

    func click(_ point: NSPoint, clicks: Int = 1) async throws {
        for count in 1...clicks {
            try mouse(.leftMouseDown, point, clicks: count)
            try await pause(20)
            try mouse(.leftMouseUp, point, clicks: count)
            try await pause(20)
        }
        try await pause()
    }

    /// Aprieta, mueve de a poco y no suelta.
    func press(_ from: NSPoint, moveTo to: NSPoint, steps: Int = 10, hold: Int = 0) async throws {
        try mouse(.leftMouseDown, from)
        if hold > 0 { try await pause(hold) }
        for step in 1...steps {
            let part = CGFloat(step) / CGFloat(steps)
            try mouse(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part))
            try await pause(8)
        }
    }
}
