import HiveCore
import SwiftUI

/// Qué cuenta Havebee, antes de contar nada: arriba al centro, hasta que elijas. No se lleva el teclado.
struct UsageStatsNotice: View {
    var stats: UsageStats = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let title = String(localized: "Havebee cuenta cuánta gente la usa, sin saber quién sos")
    static let detail = String(localized: "Una vez por día manda un número al azar, la versión de Havebee, la de macOS y si tu Mac es Apple Silicon o Intel. Nada de tus proyectos, charlas ni archivos.")

    var body: some View {
        ZStack {
            if stats.showsNotice {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "chart.bar.fill")
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(Self.title)
                            .font(HiveFont.heading)
                        Text(Self.detail)
                            .foregroundStyle(Color.primary.opacity(0.75))
                        HStack(spacing: 8) {
                            Button("Entendido") { stats.answerNotice(send: true) }
                            Button("No enviar") { stats.answerNotice(send: false) }
                            Text("Se cambia en Ajustes › Privacidad.")
                                .foregroundStyle(Color.primary.opacity(0.75))
                        }
                        .padding(.top, 3)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .font(HiveFont.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(maxWidth: 480)
                .hiveFloating(in: RoundedRectangle(cornerRadius: 12, style: .continuous), dark: true)
                .transition(.floating(from: .top, reduceMotion: reduceMotion))
                .onAppear { stats.noticeAppeared() }
            }
        }
        .animation(.easeOut(duration: 0.2), value: stats.showsNotice)
    }
}
