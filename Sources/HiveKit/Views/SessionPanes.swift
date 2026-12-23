import AppKit
import HiveCore
import SwiftUI

/// El lugar de la terminal en una sesión: ella sola o, con otra al lado, dos paneles con un divisor en el medio.
struct SessionPanes: View {
    @Environment(AppStore.self) private var store
    /// La elegida: la que tiene el teclado.
    let sessionId: UUID
    /// Qué parte del lugar le toca al panel de la izquierda.
    @AppStorage("sessionPaneFraction") private var fraction = 0.5

    var body: some View {
        let pair = store.openPair.flatMap { $0.contains(sessionId) ? $0 : nil }
        GeometryReader { geometry in
            let split = pair == nil ? nil : PaneSplit(width: geometry.size.width, fraction: fraction)
            // Cada panel es de su sesión: al abrir, cerrar o cambiar el de al lado, la que sigue a la vista se queda
            // en el mismo lugar y su terminal cambia de tamaño una sola vez.
            let shown = split == nil ? [sessionId] : pair.map { [$0.left, $0.right] } ?? [sessionId]
            VStack(spacing: 0) {
                if split == nil, let hidden = pair?.other(than: sessionId) {
                    HiddenPaneBar(sessionId: hidden, pair: pair)
                }
                HStack(spacing: split == nil ? 0 : PaneSplit.divider) {
                    ForEach(shown, id: \.self) { id in
                        SessionPane(sessionId: id, side: split == nil ? nil : pair?.side(of: id), hasKeyboard: id == sessionId)
                            .frame(width: split.map { id == pair?.left ? $0.left : $0.right } ?? geometry.size.width)
                    }
                }
                .overlay(alignment: .leading) {
                    if let split {
                        PaneDivider(split: split, fraction: $fraction)
                            .padding(.leading, split.left)
                    }
                }
            }
            // La pestaña se elige con una animación: acá cada paso sería otro cambio de tamaño.
            .transaction(value: shown) { $0.animation = nil }
            .onChange(of: pair == nil || split != nil, initial: true) { _, fits in store.pairFits = fits }
        }
    }
}

/// Una sesión en su panel: la terminal con sus avisos, o por qué no se puede abrir.
private struct SessionPane: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(TerminalPreferences.themeKey) private var terminalTheme = TerminalPreferences.Theme.system.rawValue
    let sessionId: UUID
    /// De qué lado está, o nil si no hay otra al lado.
    let side: SessionPair.Side?
    let hasKeyboard: Bool

    var body: some View {
        if let ctx = store.sessionContext(sessionId), let rt = store.runtimes[sessionId] {
            VStack(spacing: 0) {
                if side == .right {
                    PaneHeader(session: ctx.session, runtime: rt, hasKeyboard: hasKeyboard)
                }
                content(ctx, rt)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(terminalBackground)
            .overlay {
                // Gris, como lo elegido en toda la app: los colores son de los estados.
                if side != nil, hasKeyboard {
                    Rectangle()
                        .strokeBorder(Theme.selection, lineWidth: 2)
                        .environment(\.colorScheme, terminalIsLight ? .light : .dark)
                        .allowsHitTesting(false)
                }
            }
            .background {
                if side != nil {
                    PaneKeyboardWatch(terminal: rt.terminal) {
                        if !hasKeyboard { store.select(.session(sessionId)) }
                    } onAsk: {
                        store.requestTerminalFocus(sessionId)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(side.map { hasKeyboard ? String(localized: "\($0.paneName): \(ctx.session.name), con el teclado") : "\($0.paneName): \(ctx.session.name)" } ?? ctx.session.name)
            .task(id: sessionId) { store.activate(sessionId) }
            // Mientras la elegida no tiene terminal, lo que escribas no puede seguir yendo a la de al lado.
            .onChange(of: side != nil && hasKeyboard && rt.terminal == nil, initial: true) { _, waiting in
                if waiting { store.releaseBesideKeyboard() }
            }
        }
    }

    @ViewBuilder private func recoveredDraft(_ session: Session) -> some View {
        if let draft = session.recoveredDraft {
            RecoveredDraftBanner(sessionId: sessionId, agent: session.kind, draft: draft)
        }
    }

    @ViewBuilder private func content(_ ctx: (project: Project, branch: Branch, session: Session), _ rt: SessionRuntime) -> some View {
        if rt.status == .dormant, let home = ctx.session.elsewhere {
            recoveredDraft(ctx.session)
            ElsewherePlaceholder(session: ctx.session, home: home)
        } else if rt.status == .dormant, let sent = ctx.session.sentAway {
            recoveredDraft(ctx.session)
            SentAwayPlaceholder(sessionId: sessionId, sent: sent)
        } else if rt.status == .dormant && !store.isActive(ctx.branch, in: ctx.project) {
            InactiveBranchPlaceholder(project: ctx.project, branch: ctx.branch) {
                store.openInactiveSession(sessionId)
            }
        } else {
            if let head = store.movedHead(for: sessionId) {
                MovedHeadBanner(project: ctx.project, branch: ctx.branch, head: head)
            }
            recoveredDraft(ctx.session)
            TerminalContainer(terminal: rt.terminal, takesFocus: hasKeyboard)
                .background(terminalBackground)
                .overlay(alignment: .bottomTrailing) {
                    if let terminal = rt.terminal {
                        TerminalEndButton(terminal: terminal)
                            .environment(\.colorScheme, terminalIsLight ? .light : .dark)
                    }
                }
                .disabled(rt.isSwitchingAgent)
                .overlay {
                    if rt.isSwitchingAgent {
                        ProgressView {
                            Text("Guardando contexto y cambiando de IA…").foregroundStyle(.primary)
                        }
                        .padding(20)
                        .hiveFloating(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    // Mientras se arma el lanzamiento (búsquedas en disco), algo que diga que viene.
                    if rt.isLaunching && rt.terminal == nil {
                        LaunchingIndicator(kind: ctx.session.kind)
                            .environment(\.colorScheme, terminalIsLight ? .light : .dark)
                    }
                }
            // El permiso se ve en la terminal misma; lo demás se explica acá.
            if rt.isRunning, rt.status != .attention, let notice = rt.notice {
                SessionNoticeBar(status: rt.status, notice: notice)
            }
            ReviewBar(sessionId: sessionId, kind: ctx.session.kind)
            if rt.status.isExited {
                ExitedBar(status: rt.status, notice: rt.notice, kind: ctx.session.kind, processStarted: rt.terminal?.hasStartedProcess ?? false,
                          startupFailure: rt.startupFailure, takesReturn: hasKeyboard) {
                    store.relaunch(sessionId)
                }
            }
        }
    }

    private var theme: TerminalPreferences.Theme { TerminalPreferences.Theme(rawValue: terminalTheme) ?? .system }
    private var terminalIsLight: Bool { theme.isLight(in: colorScheme) }
    private var terminalBackground: Color { theme.background(in: colorScheme) }
}

extension TerminalPreferences.Theme {
    /// Si la terminal usa la paleta clara (según el ajuste y el sistema).
    func isLight(in scheme: ColorScheme) -> Bool {
        switch self {
        case .light: true
        case .dark: false
        case .system: scheme == .light
        }
    }

    /// El mismo fondo que la terminal (oscuro o claro según el ajuste y el sistema).
    func background(in scheme: ColorScheme) -> Color {
        Color(nsColor: isLight(in: scheme) ? TerminalPalette.light.background : TerminalPalette.dark.background)
    }
}

// MARK: - Encabezado y franja

extension SessionPair.Side {
    var paneName: String { self == .left ? String(localized: "Panel izquierdo") : String(localized: "Panel derecho") }
    var symbol: String { self == .left ? "rectangle.lefthalf.filled" : "rectangle.righthalf.filled" }
    var shortcut: HiveCommands.Shortcut { self == .left ? .leftPane : .rightPane }
}

/// Lo que la pestaña ya dice del primer panel, arriba del segundo: la IA, el nombre y el estado.
private struct PaneHeader: View {
    @Environment(AppStore.self) private var store
    let session: Session
    let runtime: SessionRuntime
    let hasKeyboard: Bool

    var body: some View {
        HStack(spacing: 7) {
            AgentLogo(kind: session.kind, size: 14)
            Text(SessionTitle.shown(session, running: runtime.runningCommand))
                .font(HiveFont.secondary.weight(hasKeyboard ? .semibold : .regular))
                .foregroundStyle(hasKeyboard ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            StatusPill(status: runtime.status, unseen: runtime.unseen, kind: session.kind, background: runtime.backgroundAgents > 0)
            ClosePaneButton { store.closeSecondPane() }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 30)
        .background(hasKeyboard ? Theme.selectionFill : .clear)
        .surfaceBackground()
    }
}

/// Con el historial abierto o la ventana angosta los dos no entran: queda el que tiene el teclado y acá está el otro.
private struct HiddenPaneBar: View {
    @Environment(AppStore.self) private var store
    @AppStorage("sessionSidePanel") private var sidePanel = ""
    let sessionId: UUID
    let pair: SessionPair?

    var body: some View {
        if let session = store.sessionContext(sessionId)?.session, let rt = store.runtimes[sessionId], let side = pair?.side(of: sessionId) {
            let title = SessionTitle.shown(session, running: rt.runningCommand)
            let status = StatusIndicator(status: rt.status, unseen: rt.unseen, kind: session.kind, background: rt.backgroundAgents > 0)
            HStack(spacing: 0) {
                Button { store.focusPane(side) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: side.symbol)
                            .foregroundStyle(.secondary)
                        AgentLogo(kind: session.kind, size: 14)
                        Text(title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        status
                        Spacer(minLength: 8)
                        Text(reason)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                    .font(HiveFont.secondary)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Ver «\(title)» acá (\(side.shortcut.description))")
                .accessibilityLabel("Ver \(title), \(status.accessibilityText). \(reason)")
                ClosePaneButton { store.toggleBeside() }
                    .padding(.leading, 8)
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .frame(height: 30)
            .surfaceBackground()
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    private var reason: String {
        switch sidePanel {
        case "history": String(localized: "No entra con «Historial» abierto")
        case "changes": String(localized: "No entra con «Cambios» abierto")
        default: String(localized: "No entra: agrandá la ventana")
        }
    }
}

private struct ClosePaneButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(HiveIcon.mark)
                .frame(width: 20, height: 20)
                .background(Color.primary.opacity(hovering ? 0.12 : 0), in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Cerrar este panel (\(HiveCommands.Shortcut.beside.description)). La sesión sigue abierta en su pestaña.")
        .accessibilityLabel("Cerrar este panel")
    }
}

// MARK: - Divisor

/// Se arrastra una línea y los paneles se acomodan al soltar: con cada cambio de tamaño, los agentes vuelven a dibujar
/// toda la pantalla.
private struct PaneDivider: View {
    let split: PaneSplit
    @Binding var fraction: Double
    /// Cuánto se movió la línea, mientras se arrastra.
    @State private var offset: Double?

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.18))
            .frame(width: 1)
            .frame(width: PaneSplit.divider)
            .frame(maxHeight: .infinity)
            .overlay {
                DividerHandle { moved in
                    offset = split.fraction(movedBy: moved) * (split.left + split.right) - split.left
                } onEnd: { moved in
                    offset = nil
                    if moved != 0 { fraction = split.fraction(movedBy: moved) }
                }
            }
            .overlay {
                if let offset {
                    Rectangle()
                        .fill(Theme.selection)
                        .frame(width: 3)
                        .offset(x: offset)
                        .allowsHitTesting(false)
                }
            }
            .help("Arrastrá para cambiar el ancho de los paneles")
            .accessibilityElement()
            .accessibilityLabel("Divisor de los paneles")
            .accessibilityValue("\(Int((fraction * 100).rounded())) % para el izquierdo")
            .accessibilityAdjustableAction { direction in
                fraction = split.fraction(movedBy: (direction == .increment ? 1 : -1) * (split.left + split.right) / 20)
            }
    }
}

private struct DividerHandle: NSViewRepresentable {
    let onDrag: (Double) -> Void
    let onEnd: (Double) -> Void

    func makeNSView(context: Context) -> Handle { Handle() }

    func updateNSView(_ view: Handle, context: Context) {
        view.onDrag = onDrag
        view.onEnd = onEnd
    }

    final class Handle: NSView {
        var onDrag: ((Double) -> Void)?
        var onEnd: ((Double) -> Void)?
        private var start: CGFloat?

        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { start = event.locationInWindow.x }
        override func mouseDragged(with event: NSEvent) {
            if let start { onDrag?(event.locationInWindow.x - start) }
        }

        override func mouseUp(with event: NSEvent) {
            if let start { onEnd?(event.locationInWindow.x - start) }
            start = nil
        }
    }
}

// MARK: - El teclado

/// Vigila un panel: un clic en cualquier parte lo elige y le pasa el teclado. También lo elige que el teclado llegue a su
/// terminal por otro camino (soltarle un archivo, Tab), así lo que dice la barra de arriba es siempre de donde escribís.
private struct PaneKeyboardWatch: NSViewRepresentable {
    let terminal: HiveTerminalView?
    let onTake: () -> Void
    let onAsk: () -> Void

    func makeNSView(context: Context) -> WatchView { WatchView(for: [.leftMouseDown, .rightMouseDown]) }

    func updateNSView(_ view: WatchView, context: Context) {
        view.terminal = terminal
        view.onTake = onTake
        view.onAsk = onAsk
        view.onMouse = { [weak view] _ in
            view?.clicked()
            return false
        }
    }

    final class WatchView: MouseWatchView {
        weak var terminal: HiveTerminalView?
        var onTake: (() -> Void)?
        var onAsk: (() -> Void)?
        private var responder: NSKeyValueObservation?

        /// Con un clic en el encabezado o en un aviso, el teclado se queda donde estaba, que puede ser un campo de texto
        /// («Buscar en el historial»): hay que pedirlo. Si el clic ya lo llevó a algún lado, como la búsqueda de esta
        /// terminal, es ahí donde querés escribir.
        func clicked() {
            let before = window?.firstResponder
            onTake?()
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, window.firstResponder === before, !hasKeyboard else { return }
                onAsk?()
            }
        }

        private var hasKeyboard: Bool {
            terminal != nil && HiveNavigator.terminal(containing: window?.firstResponder) === terminal
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            responder = window?.observe(\.firstResponder) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, self.hasKeyboard else { return }
                    self.onTake?()
                }
            }
        }
    }
}

/// ⌥ clic en una pestaña o en una fila del árbol. Con los eventos y no con un gesto, que en la lista del árbol se mete
/// con el clic que la elige.
struct OptionClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> MouseWatchView { MouseWatchView(for: .leftMouseDown) }

    func updateNSView(_ view: MouseWatchView, context: Context) {
        view.onMouse = { event in
            guard event.modifierFlags.intersection([.command, .option, .shift, .control]) == .option else { return false }
            // El segundo clic de un doble clic desharía el primero.
            if event.clickCount == 1 { action() }
            return true
        }
    }
}

/// Ve los clics que caen en su lugar antes que nadie, sin taparlos. `onMouse` devuelve true si se ocupó.
class MouseWatchView: NSView {
    var onMouse: ((NSEvent) -> Bool)?
    private let events: NSEvent.EventTypeMask
    private var monitor: Any?

    init(for events: NSEvent.EventTypeMask) {
        self.events = events
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        // Lo visible solo, sin sus bordes, puede ser la ventana entera; sin lo visible, contaría lo que quedó afuera
        // al desplazar la lista.
        guard let window, event.window === window, window.attachedSheet == nil, bounds.contains(point), visibleRect.contains(point),
              !FloatingZone.covers(event.locationInWindow, in: window) else { return false }
        return onMouse?(event) ?? false
    }
}

/// Va detrás de un aviso que flota sobre toda la ventana: un clic ahí es para el aviso, no para el panel o la pestaña que
/// tapa.
struct FloatingZone: NSViewRepresentable {
    static func covers(_ point: NSPoint, in window: NSWindow) -> Bool {
        Zone.shown.allObjects.contains { $0.window === window && $0.bounds.contains($0.convert(point, from: nil)) }
    }

    func makeNSView(context: Context) -> Zone { Zone() }
    func updateNSView(_ zone: Zone, context: Context) {}

    final class Zone: NSView {
        fileprivate static let shown = NSHashTable<Zone>.weakObjects()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { Self.shown.remove(self) } else { Self.shown.add(self) }
        }
    }
}

extension AppStore {
    /// Le saca el teclado a la terminal de al lado, si lo tenía.
    func releaseBesideKeyboard() {
        guard case .session(let id)? = selection, let other = openPair?.other(than: id).flatMap({ runtimes[$0]?.terminal }),
              let window = other.window, HiveNavigator.terminal(containing: window.firstResponder) === other else { return }
        window.makeFirstResponder(nil)
    }
}
