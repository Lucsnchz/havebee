import HiveCore
import SwiftUI

/// Un permiso de Claude en su tarjeta del Inicio: el pedido entero, «Rechazar» y «Permitir una vez».
///
/// Está pensada para que nada lo conteste sin querer: los botones no toman el teclado, no andan hasta medio segundo
/// después de que aparecen o cambian de lugar, y permitir espera a que todo el pedido haya estado a la vista.
struct HomePermissionView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.controlActiveState) private var activeState
    let session: Session
    let offer: PermissionOffer
    /// Cuántos esperan en esta sesión, contando este y los que se contestan solo en la terminal.
    let count: Int
    @State private var seen = SeenRanges()
    @State private var text = Extent()
    /// La parte del cuadro que no tapa el borde del Inicio.
    @State private var window: ClosedRange<CGFloat> = 0...0
    @State private var place = CGPoint.zero
    /// Con qué aspecto pasó medio segundo quieta a la vista, y desde cuándo está así.
    @State private var settled: Look?
    @State private var shownAt = ProcessInfo.processInfo.systemUptime

    static let maxTextHeight: CGFloat = 180
    static let delay: TimeInterval = 0.5

    /// El alto del pedido y desde dónde se ve en su cuadro.
    private struct Extent: Equatable {
        var height: CGFloat = 0
        var top: CGFloat = 0
    }

    private struct Look: Equatable {
        let place: CGPoint
        let isActive: Bool
    }

    private var look: Look { Look(place: place, isActive: activeState != .inactive) }

    var body: some View {
        let isReady = settled == look && look.isActive
        VStack(alignment: .leading, spacing: 8) {
            request
            if offer.answer != nil {
                Text("Mandando tu respuesta…")
                    .font(HiveFont.secondary)
                    .foregroundStyle(Theme.secondaryText)
            } else {
                if !seen.isComplete {
                    Text("Para permitirlo, primero recorrelo entero.")
                        .font(HiveFont.secondary)
                        .foregroundStyle(Theme.secondaryText)
                }
                HStack(spacing: 8) {
                    Button("Rechazar") { decide(false) }
                        .focusable(false)
                        .disabled(!isReady)
                        .help("Claude no lo hace y sigue sin eso")
                        .accessibilityLabel("Rechazar: \(session.name)")
                    Button("Permitir una vez") { decide(true) }
                        .focusable(false)
                        .disabled(!isReady || !seen.isComplete)
                        .help(seen.isComplete ? "Solo este pedido. El próximo te lo vuelve a preguntar."
                            : "Primero recorré el pedido entero, hasta el final")
                        .accessibilityLabel("Permitir una vez: \(session.name)")
                    Spacer(minLength: 0)
                    if count > 1 {
                        Text("1 de \(count)")
                            .font(HiveFont.meta)
                            .foregroundStyle(Theme.secondaryText)
                            .help("Esta sesión te espera por \(count) pedidos. Al contestar este aparece el que sigue.")
                    }
                }
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Un clic acá nunca abre la sesión, que es el botón que está debajo de la tarjeta.
        .contentShape(Rectangle())
        .onTapGesture {}
        .onGeometryChange(for: CGPoint.self) { proxy in
            let frame = proxy.frame(in: .global)
            return CGPoint(x: frame.minX.rounded(), y: frame.maxY.rounded())
        } action: { place = $0 }
        .task(id: look) {
            shownAt = ProcessInfo.processInfo.systemUptime
            try? await Task.sleep(for: .seconds(Self.delay))
            // Leído recién ahora: al aparecer, el lugar se conoce después de que esto arrancó.
            if !Task.isCancelled { settled = look }
        }
    }

    private func decide(_ allow: Bool) {
        guard store.homeReplies.isDeliberate(since: shownAt + Self.delay) else { return }
        store.answerPermission(offer.id, of: session.id, allow: allow)
    }

    private var request: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(offer.details.parts.enumerated()), id: \.offset) { _, part in
                    VStack(alignment: .leading, spacing: 2) {
                        if let label = part.label {
                            Text(verbatim: label)
                                .font(HiveFont.meta)
                                .foregroundStyle(Theme.secondaryText)
                        }
                        // Cada renglón del pedido va aparte: así se distingue de uno que siguió abajo porque no entraba.
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(part.lines.enumerated()), id: \.offset) { _, line in
                                Text(verbatim: line.isEmpty ? " " : line)
                                    .font(HiveFont.mono)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Extent.self) { proxy in
                Extent(height: proxy.size.height, top: proxy.bounds(of: .scrollView)?.minY ?? 0)
            } action: { new in
                text = new
                noteSeen()
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: boxHeight)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
            let height = proxy.size.height
            guard let visible = proxy.bounds(of: .scrollView) else { return 0...height }
            let top = min(max(visible.minY, 0), height)
            return top...max(top, min(visible.maxY, height))
        } action: { new in
            window = new
            noteSeen()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lo que pide")
    }

    private var boxHeight: CGFloat { min(max(text.height, 24), Self.maxTextHeight) }

    /// Anota lo que se ve ahora del pedido.
    private func noteSeen() {
        guard window.upperBound > window.lowerBound else { return }
        seen.show(Double(text.top + window.lowerBound)...Double(text.top + min(window.upperBound, boxHeight)), of: Double(text.height))
    }
}
