import AppKit
import SwiftUI

/// Una vista en una ventana fuera de la pantalla y un mouse que solo existe para ella: los eventos van directo a
/// esa ventana.
@MainActor
final class OffscreenMouse {
    let window: NSWindow
    let host: NSView

    init(_ view: some View, size: CGSize) async {
        await SharedMouse.take()
        _ = NSApplication.shared
        host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        window = ActiveWindow(contentRect: NSRect(origin: NSPoint(x: -9000, y: -9000), size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(300))
    }

    deinit {
        MainActor.assumeIsolated {
            window.close()
            SharedMouse.release()
        }
    }

    /// `point`: desde la esquina de arriba a la izquierda, como en SwiftUI.
    func send(_ type: NSEvent.EventType, _ point: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x, y: host.bounds.height - point.y), modifierFlags: modifiers,
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                             eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { return }
        window.sendEvent(event)
    }

    func click(_ point: CGPoint, modifiers: NSEvent.ModifierFlags = []) async throws {
        try await drag([point], modifiers: modifiers)
    }

    /// Aprieta en el primer punto, pasa por los demás y suelta en el último.
    func drag(_ points: [CGPoint], modifiers: NSEvent.ModifierFlags = []) async throws {
        guard let first = points.first, let last = points.last else { return }
        send(.leftMouseDown, first, modifiers: modifiers)
        try await Task.sleep(for: .milliseconds(30))
        for point in points.dropFirst() {
            send(.leftMouseDragged, point, modifiers: modifiers)
            try await Task.sleep(for: .milliseconds(30))
        }
        send(.leftMouseUp, last, modifiers: modifiers)
        try await Task.sleep(for: .milliseconds(120))
    }
}
