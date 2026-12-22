import AppKit
import ObjectiveC

/// Correr las pruebas no tiene que molestar a quien usa la computadora: ninguna ventana aparece en la pantalla ni la app
/// pasa al frente. Sin esto, macOS trae de vuelta a la pantalla las que tienen título aunque se abran afuera.
@MainActor
enum HiddenWindows {
    /// Se instala una vez, al armar el primer `TestWorld` o los primeros ajustes de prueba.
    static let installed: Void = {
        replace(NSWindow.self, #selector(NSWindow.constrainFrameRect(_:to:))) { _ in
            { _, frame, _ in frame } as @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect
        }
        for selector in [#selector(NSWindow.makeKeyAndOrderFront(_:)), #selector(NSWindow.orderFront(_:))] {
            replace(NSWindow.self, selector) { original in
                let show = unsafeBitCast(original, to: (@convention(c) (NSWindow, Selector, Any?) -> Void).self)
                return { window, sender in
                    MainActor.assumeIsolated { moveAway(window) }
                    show(window, selector, sender)
                } as @convention(block) (NSWindow, Any?) -> Void
            }
        }
        let regardless = #selector(NSWindow.orderFrontRegardless)
        replace(NSWindow.self, regardless) { original in
            let show = unsafeBitCast(original, to: (@convention(c) (NSWindow, Selector) -> Void).self)
            return { window in
                MainActor.assumeIsolated { moveAway(window) }
                show(window, regardless)
            } as @convention(block) (NSWindow) -> Void
        }
        replace(NSApplication.self, #selector(NSApplication.activate(ignoringOtherApps:))) { _ in
            { _, _ in } as @convention(block) (NSApplication, Bool) -> Void
        }
        // Las hojas y los carteles se muestran por otro camino: se corren antes de que se dibuje el cuadro.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.beforeTimers, .beforeSources, .beforeWaiting]).rawValue, true, -1_000_000) { _, _ in
            MainActor.assumeIsolated { NSApp?.windows.filter(\.isVisible).forEach(moveAway) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }()

    private static func moveAway(_ window: NSWindow) {
        guard NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) else { return }
        window.setFrameOrigin(NSPoint(x: -9000 - window.frame.width, y: -9000))
    }

    private static func replace(_ type: AnyClass, _ selector: Selector, with make: (IMP) -> Any) {
        guard let method = class_getInstanceMethod(type, selector) else { return }
        method_setImplementation(method, imp_implementationWithBlock(make(method_getImplementation(method))))
    }
}
