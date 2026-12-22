import HiveCore
import SwiftUI

/// Si subiste a leer en una terminal, y si desde entonces llegó algo nuevo abajo.
@Observable @MainActor
final class TerminalReading {
    private(set) var isAway = false
    private(set) var hasNewOutput = false

    /// `newLines`: la salida que acaba de llegar agregó renglones. Un agente que redibuja el mismo
    /// («Pensando…») no trae nada nuevo.
    func update(isAway: Bool, newLines: Bool = false) {
        if self.isAway != isAway { self.isAway = isAway }
        let hasNew = isAway && (hasNewOutput || newLines)
        if hasNewOutput != hasNew { hasNewOutput = hasNew }
    }
}

/// «↓ Ir al final», abajo a la derecha de la terminal mientras leés más arriba. Deja libre el borde, que es
/// de la barra de desplazamiento.
struct TerminalEndButton: View {
    let terminal: HiveTerminalView
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func text(hasNewOutput: Bool) -> String { hasNewOutput ? String(localized: "Hay salida nueva") : String(localized: "Ir al final") }

    var body: some View {
        let reading = terminal.reading
        ZStack {
            if reading.isAway {
                Button { terminal.scrollToEnd() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down")
                            .foregroundStyle(reading.hasNewOutput ? Theme.accent : .secondary)
                        Text(Self.text(hasNewOutput: reading.hasNewOutput))
                    }
                    .font(HiveFont.secondary.weight(.medium))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Volver a lo último de la terminal")
                .accessibilityLabel(reading.hasNewOutput ? "Hay salida nueva. Ir al final de la terminal" : "Ir al final de la terminal")
                .transition(.opacity)
            }
        }
        .padding(.trailing, TerminalScrollBar.width + 8)
        .padding(.bottom, 12)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: reading.isAway)
    }
}
