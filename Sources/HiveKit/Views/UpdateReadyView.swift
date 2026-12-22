import HiveCore
import SwiftUI

/// «Versión lista», al pie del riel y del árbol: solo aparece cuando hay una versión nueva bajada.
struct UpdateReadyButton: View {
    @Environment(AppStore.self) private var store
    var updates: AppUpdates = .shared
    var compact = false
    /// Van acá y no afuera: sin versión lista no ocupa nada.
    var insets = EdgeInsets()
    @State private var showsOptions = false
    @State private var hovering = false

    var body: some View {
        if let version = updates.readyVersion {
            Button {
                showsOptions = true
            } label: {
                Group {
                    if compact {
                        VStack(spacing: 3) {
                            icon
                            Text(updates.waitsForCalm ? "Se reinicia sola" : "Versión lista")
                                .font(HiveFont.meta.weight(.semibold))
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 2)
                    } else {
                        HStack(spacing: 7) {
                            icon
                            Text(updates.waitsForCalm ? "Se reinicia sola" : "Versión \(version) lista")
                                .font(HiveFont.secondary.weight(.semibold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                    }
                }
                .frame(maxWidth: compact ? 64 : .infinity, minHeight: 28, alignment: compact ? .center : .leading)
                .padding(.vertical, compact ? 6 : 2)
                .background(Theme.accent.opacity(hovering ? 0.24 : 0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(updates.waitsForCalm ? "Havebee \(version) se instala cuando nadie esté trabajando"
                  : "Havebee \(version) está bajada: elegí cuándo reiniciar")
            .accessibilityLabel(updates.waitsForCalm ? "Havebee \(version) se instala cuando nadie esté trabajando" : "Versión \(version) lista")
            .popover(isPresented: $showsOptions, arrowEdge: .trailing) {
                UpdateReadyPopover(version: version, updates: updates) { showsOptions = false }
                    .environment(store)
            }
            .padding(insets)
        }
    }

    private var icon: some View {
        Image(systemName: updates.waitsForCalm ? "hourglass" : "arrow.down.circle.fill")
            .font(compact ? HiveIcon.button.weight(.semibold) : HiveFont.heading)
            .foregroundStyle(Theme.accent)
    }
}

/// Qué se corta, qué vuelve y cuándo reiniciar.
struct UpdateReadyPopover: View {
    @Environment(AppStore.self) private var store
    let version: String
    var updates: AppUpdates = .shared
    let close: () -> Void

    var body: some View {
        let summary = store.restartSummary()
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Havebee \(version) está lista")
                    .font(HiveFont.heading)
                Text("Se instala reiniciando la app: tarda unos segundos.")
                    .font(HiveFont.secondary)
                    .foregroundStyle(Theme.secondaryText)
            }
            VStack(alignment: .leading, spacing: 7) {
                ForEach(summary.lines, id: \.text) { line in
                    switch line.kind {
                    case .stops: row("xmark.circle", Theme.danger, line.text)
                    case .resumes: row("arrow.clockwise", Theme.info, line.text)
                    case .unsent: row("pencil", Theme.danger, line.text)
                    case .continues: row("play.circle", Theme.info, line.text)
                    }
                }
                row("checkmark.circle", Theme.info, summary.isEmpty && summary.continuing.isEmpty ? String(localized: "No hay nada trabajando: todas las conversaciones quedan guardadas.")
                    : String(localized: "Las demás conversaciones quedan guardadas."))
                if summary.unsent.isEmpty, store.leavingOnRestart == .nothing {
                    row("pencil", Theme.secondaryText, String(localized: "Lo que tengas escrito sin mandar se pierde."))
                }
            }
            Divider()
            if updates.waitsForCalm {
                Text("Esperando a que no haya nada trabajando ni a medio escribir. Después se reinicia sola.")
                    .font(HiveFont.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 8) {
                Button { close(); updates.restartNow() } label: { wide(String(localized: "Reiniciar ahora")) }
                    .buttonStyle(.hiveProminent)
                    .help("Cierra Havebee, instala la versión nueva y la vuelve a abrir")
                if updates.waitsForCalm {
                    Button { close(); updates.stopWaiting() } label: { wide(String(localized: "Dejar de esperar")) }
                        .help("Se instala cuando cierres Havebee")
                } else {
                    // Si lo que trabaja sigue igual, no hay nada que esperar.
                    if store.isBusyForRestart || summary.continuing.isEmpty {
                        Button {
                            close()
                            updates.restartWhenCalm { [store] in store.isBusyForRestart }
                        } label: { wide(String(localized: "Cuando nadie esté trabajando")) }
                            .help("Espera a que no haya agentes trabajando o pidiendo permiso, comandos corriendo ni un pedido a medio escribir. Lo podés cancelar.")
                    }
                    Button(action: close) { wide(String(localized: "Al cerrar")) }
                        .help("No reinicia: se instala cuando cierres Havebee")
                }
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private func wide(_ title: String) -> some View {
        Text(title).frame(maxWidth: .infinity)
    }

    private func row(_ symbol: String, _ color: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(HiveFont.secondary)
    }
}
