import HiveCore
import SwiftUI

/// Franja arriba al centro mientras git no puede decir en qué rama está un proyecto. Se va sola cuando
/// vuelve a contestar.
struct GitProblemBanner: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false

    /// `places`: los proyectos donde falla, o vacío si falla en todos.
    static func title(in places: [String]) -> String {
        places.isEmpty ? "git no responde" : "git no responde en \(NameList.text(places))"
    }

    var body: some View {
        ZStack {
            if let problem = store.gitProblem {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(Self.title(in: store.gitProblemPlaces))
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(problem.message)
                            .foregroundStyle(Color.primary.opacity(0.75))
                            .lineLimit(3)
                            .textSelection(.enabled)
                            .help(problem.message)
                        if let fix = problem.fix {
                            HStack(spacing: 8) {
                                Text(fix)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .textSelection(.enabled)
                                Button(copied ? "Copiado" : "Copiar") {
                                    ExternalApps.copyToPasteboard(fix)
                                    copied = true
                                }
                                .buttonStyle(.plain)
                                .fontWeight(.semibold)
                                .foregroundStyle(Theme.accent)
                                .help("Copiar el comando para pegarlo en una terminal")
                            }
                            .padding(.vertical, 1)
                        }
                        Text("Mientras tanto vale la última rama conocida. Se reintenta solo.")
                            .foregroundStyle(Color.primary.opacity(0.75))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Button {
                        store.hideGitProblem()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Cerrar")
                    .accessibilityLabel("Cerrar")
                }
                .font(.system(size: 12))
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .padding(.vertical, 10)
                .frame(maxWidth: 460)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
                // Siempre oscura, como el aviso de deshacer.
                .environment(\.colorScheme, .dark)
                .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.gitProblem)
        .onChange(of: store.gitProblem) { copied = false }
    }
}
