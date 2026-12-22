import AppKit
import HiveCore

/// Barra de desplazamiento de la terminal: va pegada al borde derecho, encima del margen, y no le saca
/// ancho al texto. Aparece al acercar el puntero al borde (se puede agarrar) y un momento cada vez que movés
/// el scroll. Reemplaza a la de SwiftTerm, que solo aparece al mover la rueda y queda más adentro.
final class TerminalScrollBar: NSView {
    static let width: CGFloat = 15
    /// A cuántos puntos del borde alcanza con acercar el puntero.
    static let reach: CGFloat = 32
    private static let knobWidth: CGFloat = 7
    private static let minimumKnob = 40.0

    weak var terminal: HiveTerminalView? {
        didSet {
            guard terminal !== oldValue else { return }
            wasAtEnd = isAtEnd
            hide(animated: false)
        }
    }
    /// Si el último aviso encontró el scroll al final.
    private var wasAtEnd = true
    /// El puntero está cerca del borde: la barra no se va.
    var pointerIsNear = false {
        didSet {
            guard pointerIsNear != oldValue else { return }
            if pointerIsNear { reveal() } else { hideSoon(after: 0.6) }
        }
    }
    private var edge: NSTrackingArea?
    private var hideTimer: Timer?
    /// Mientras la arrastrás: a cuánto del borde de arriba del tirador la agarraste.
    private var grabOffset: Double?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.scrollBar)
        setAccessibilityLabel("Desplazamiento de la terminal")
    }

    required init?(coder: NSCoder) { fatalError("No se usa desde storyboards") }

    // MARK: - Mostrar y esconder

    /// Cambió el scroll. SwiftTerm avisa igual cuando lo corre la salida y en cada redibujo de un agente
    /// trabajando: la barra se deja ver solo si lo moviste vos (`byHand`). La salida nunca deja el final ni
    /// vuelve a él, así que eso también es tuyo: una búsqueda, seleccionar hacia arriba, escribir.
    func scrolled(byHand: Bool) {
        let moved = byHand || isAtEnd != wasAtEnd
        wasAtEnd = isAtEnd
        if moved { reveal() } else { contentChanged() }
    }

    /// Llegó salida: si la barra está a la vista (o tendría que estarlo), sigue al contenido.
    func contentChanged() {
        if isHidden {
            if pointerIsNear { reveal() }
        } else if canScroll {
            needsDisplay = true
        } else {
            hide(animated: false)
        }
    }

    private var canScroll: Bool { terminal?.canScroll == true }
    private var isAtEnd: Bool { !canScroll || (terminal?.scrollPosition ?? 1) >= 1 }

    /// Se deja ver un momento.
    func reveal() {
        guard canScroll else {
            hide(animated: false)
            return
        }
        isHidden = false
        alphaValue = 1
        needsDisplay = true
        hideSoon(after: 1.5)
    }

    private func hideSoon(after delay: TimeInterval) {
        hideTimer?.invalidate()
        guard !pointerIsNear, grabOffset == nil else { return }
        hideTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide(animated: true) }
        }
    }

    private func hide(animated: Bool) {
        hideTimer?.invalidate()
        guard !isHidden else { return }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            isHidden = true
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // Si volvió a mostrarse mientras se iba, queda.
            MainActor.assumeIsolated { if let self, self.alphaValue == 0 { self.isHidden = true } }
        })
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil else { return }
        grabOffset = nil
        pointerIsNear = false
        hide(animated: false)
    }

    // MARK: - Puntero

    /// La franja del borde derecho de `host` donde alcanza con acercarse.
    func watchEdge(of host: NSView) {
        if let edge { host.removeTrackingArea(edge) }
        let strip = NSRect(x: host.bounds.maxX - Self.reach, y: 0, width: Self.reach, height: host.bounds.height)
        let area = NSTrackingArea(rect: strip, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self)
        host.addTrackingArea(area)
        edge = area
    }

    override func mouseEntered(with event: NSEvent) { pointerIsNear = true }
    override func mouseExited(with event: NSEvent) { pointerIsNear = false }

    /// Agarrar el tirador lo arrastra; tocar arriba o abajo avanza una pantalla.
    override func mouseDown(with event: NSEvent) {
        guard let knob else { return }
        let y = y(of: event)
        if knob.contains(y) {
            grabOffset = y - knob.top
        } else if y < knob.top {
            terminal?.pageUp()
        } else {
            terminal?.pageDown()
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let knob, let grabOffset else { return }
        terminal?.scroll(toPosition: knob.position(at: y(of: event) - grabOffset))
    }

    override func mouseUp(with event: NSEvent) {
        grabOffset = nil
        reveal()
    }

    /// Con el puntero sobre la barra, la rueda sigue moviendo la terminal.
    override func scrollWheel(with event: NSEvent) {
        guard let terminal else { return }
        if !terminal.handleScrollWheel(event) { terminal.scrollWheel(with: event) }
    }

    private func y(of event: NSEvent) -> Double { convert(event.locationInWindow, from: nil).y }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    // MARK: - Dibujo

    /// Arriba es 0, como en `ScrollKnob`.
    override var isFlipped: Bool { true }

    var knob: ScrollKnob? {
        guard let terminal, terminal.canScroll else { return nil }
        return ScrollKnob(track: bounds.height, visible: terminal.scrollThumbsize, position: terminal.scrollPosition, minimum: Self.minimumKnob)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let knob, let terminal else { return }
        let shape = NSRect(x: bounds.maxX - Self.knobWidth - 3, y: knob.top + 2, width: Self.knobWidth, height: max(knob.length - 4, 0))
        terminal.nativeForegroundColor.withAlphaComponent(grabOffset == nil ? 0.4 : 0.6).setFill()
        NSBezierPath(roundedRect: shape, xRadius: Self.knobWidth / 2, yRadius: Self.knobWidth / 2).fill()
    }

    override func accessibilityValue() -> Any? { terminal?.scrollPosition }
}
