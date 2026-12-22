import AppKit
import HiveCore
import SwiftUI

/// El scroll del Historial: acompaña lo que llega si estás al final y no se mueve si estás leyendo más arriba.
/// Va contra el NSScrollView porque SwiftUI recién dice dónde estás desde macOS 15, y su «ir a» queda corto
/// cuando la lista todavía no midió las filas del final.
@Observable @MainActor
final class HistoryScroll {
    /// Lo que llegó mientras leías más arriba.
    private(set) var newMessages = 0
    @ObservationIgnored private var position = ReadingPosition()
    @ObservationIgnored private var entries: [HistoryEntry] = []
    @ObservationIgnored private var lastSeen: HistoryEntry?
    @ObservationIgnored private weak var view: NSScrollView?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var isScrollingByHand = false
    @ObservationIgnored private var wheelMonitor: Any?
    @ObservationIgnored private var arrival: Task<Void, Never>?

    /// La lista que se muestra. `following` es false mientras buscás: ahí manda el resultado elegido.
    func show(_ entries: [HistoryEntry], following: Bool) {
        self.entries = entries
        if lastSeen == nil { lastSeen = entries.last }
        if following && position.followsEnd {
            goToEnd()
        } else {
            position.stay()
            newMessages = ReadingPosition.newMessages(in: entries, after: lastSeen)
        }
    }

    func goToEnd() {
        position.follow()
        markRead()
        arrival?.cancel()
        // Las filas nuevas se miden al dibujarse y el final se corre: se insiste hasta que se queda quieto.
        arrival = Task { [weak self] in
            for _ in 0..<5 {
                guard let self, !Task.isCancelled, self.position.followsEnd else { return }
                self.scrollToEnd()
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            self?.position.arrived()
        }
    }

    /// Se va a un mensaje puntual.
    func stay() {
        position.stay()
        arrival?.cancel()
    }

    // MARK: - NSScrollView

    func attach(_ scroll: NSScrollView?) {
        guard scroll !== view else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        wheelMonitor.map(NSEvent.removeMonitor)
        wheelMonitor = nil
        view = scroll
        guard let scroll else { return }
        scroll.contentView.postsBoundsChangedNotifications = true
        observe(NSView.boundsDidChangeNotification, scroll.contentView) { $0.moved() }
        if let document = scroll.documentView {
            document.postsFrameChangedNotifications = true
            observe(NSView.frameDidChangeNotification, document) { $0.resized() }
        }
        observe(NSScrollView.willStartLiveScrollNotification, scroll) { $0.isScrollingByHand = true }
        observe(NSScrollView.didEndLiveScrollNotification, scroll) { $0.isScrollingByHand = false }
        // La rueda de un mouse avisa recién después de mover la lista: se la mira antes.
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.wheelTurned(event) }
            return event
        }
        if position.followsEnd { goToEnd() }
    }

    private func observe(_ name: Notification.Name, _ object: NSView, _ action: @escaping @MainActor (HistoryScroll) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        })
    }

    private var end: CGFloat {
        guard let view, let document = view.documentView else { return 0 }
        return max(document.frame.height - view.contentView.bounds.height, 0)
    }

    private func moved() {
        guard let view else { return }
        let top = view.contentView.bounds.minY
        position.moved(top: top, distanceToEnd: end - top, byHand: isScrollingByHand)
        if position.isAtEnd { markRead() }
    }

    /// Girarla hacia arriba corta el ir al final: desde ahí, subir es tuyo.
    private func wheelTurned(_ event: NSEvent) {
        guard event.scrollingDeltaY > 0, let view, event.window === view.window,
              view.bounds.contains(view.convert(event.locationInWindow, from: nil)) else { return }
        arrival?.cancel()
        position.arrived()
    }

    /// Con la Mac cargada las filas pueden terminar de medirse bastante después de haber ido al final.
    private func resized() {
        guard position.followsEnd, !isScrollingByHand, view.map({ end - $0.contentView.bounds.minY > 0.5 }) == true else { return }
        goToEnd()
    }

    private func scrollToEnd() {
        guard let view, abs(end - view.contentView.bounds.minY) > 0.5 else { return }
        view.contentView.scroll(to: NSPoint(x: 0, y: end))
        view.reflectScrolledClipView(view.contentView)
    }

    private func markRead() {
        lastSeen = entries.last
        if newMessages != 0 { newMessages = 0 }
    }
}

/// Le pasa a `HistoryScroll` el NSScrollView donde vive la lista.
struct HistoryScrollReader: NSViewRepresentable {
    let scroll: HistoryScroll

    final class Reader: NSView {
        var scroll: HistoryScroll?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scroll?.attach(window == nil ? nil : enclosingScrollView)
        }
    }

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.scroll = scroll
        return view
    }

    func updateNSView(_ view: Reader, context: Context) {}
}
