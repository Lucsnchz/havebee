import AppKit
import HiveCore
import SwiftUI

/// Globito con cuántas sesiones te esperan, el mismo en el Inicio y en los proyectos, en el riel y
/// en el árbol. Si alguna necesita permiso es naranja y cuenta solo esas, con «!» delante (así no
/// depende solo del color), como «Necesitan permiso» en el Inicio; si alguna se cortó, lo mismo en
/// rojo; si no, es verde y cuenta las que te esperan. El desglose completo va en VoiceOver y en el globo de
/// ayuda (en el riel, en el cartelito con el nombre).
struct ActivityBadge: View {
    let activity: Activity
    /// Con un borde del color de la ventana, para despegarlo del ícono sobre el que se apoya.
    var outlined = false

    /// «!1» si una pide permiso o se cortó (aunque otra te espere: el color es de esas), «2» si dos te
    /// esperan y ninguna pide permiso ni se cortó; nil si no hay nada.
    static func text(_ activity: Activity) -> String? {
        switch activity.ring {
        case .attention: "!\(activity.attention)"
        case .failed: "!\(activity.failed)"
        case .pending: "\(activity.pending)"
        case .working, .none: nil
        }
    }

    /// Lo mismo para VoiceOver y para el globo de ayuda: «Una sesión necesita permiso»,
    /// «3 sesiones te esperan, una necesita permiso»…
    static func accessibilityText(_ activity: Activity) -> String? {
        accessibilityPhrase(activity).map { $0.prefix(1).uppercased() + $0.dropFirst() }
    }

    /// El globo de ayuda de un botón que además muestra el globito: lo que te espera y qué hace al tocarlo.
    static func help(_ activity: Activity, action: String) -> String {
        [accessibilityText(activity), action].compactMap { $0 }.joined(separator: ". ")
    }

    /// Lo mismo, en minúscula, para decirlo después de un nombre: «Inicio, una sesión te espera».
    static func accessibilityPhrase(_ activity: Activity) -> String? {
        let waiting = activity.waitingForYou
        guard waiting > 0 else { return nil }
        if activity.attention == waiting {
            return waiting == 1 ? String(localized: "una sesión necesita permiso") : String(localized: "\(waiting) sesiones necesitan permiso")
        }
        if activity.failed == waiting {
            return waiting == 1 ? String(localized: "una sesión se cortó") : String(localized: "\(waiting) sesiones se cortaron")
        }
        var parts = [waiting == 1 ? String(localized: "una sesión te espera") : String(localized: "\(waiting) sesiones te esperan")]
        if activity.attention > 0 {
            parts.append(activity.attention == 1 ? String(localized: "una necesita permiso") : String(localized: "\(activity.attention) necesitan permiso"))
        }
        if activity.failed > 0 { parts.append(activity.failed == 1 ? String(localized: "una se cortó") : String(localized: "\(activity.failed) se cortaron")) }
        return parts.joined(separator: ", ")
    }

    /// Lo que dice VoiceOver del Inicio, en el árbol y en el riel: «Inicio, 2 sesiones te esperan,
    /// una necesita permiso».
    static func homeAccessibilityText(_ activity: Activity) -> String {
        accessibilityPhrase(activity).map { String(localized: "Inicio, \($0)") } ?? String(localized: "Inicio")
    }

    /// Lo que dice VoiceOver de un proyecto, igual en el riel y en el árbol: el nombre, si está
    /// fijado y lo que te espera, con el permiso incluido (lo que el globito dice con el «!», así
    /// no depende del color del aro): «ecommerce, fijado, una sesión necesita permiso», «bevo,
    /// 3 sesiones te esperan, una necesita permiso» o «bevo, sin actividad hoy». Las que trabajan
    /// van en `projectAccessibilityValue`.
    static func projectAccessibilityLabel(_ name: String, pinned: Bool, activity: Activity, isActive: Bool) -> String {
        var parts = [name]
        if pinned { parts.append(String(localized: "fijado")) }
        if let waiting = accessibilityPhrase(activity) {
            parts.append(waiting)
        } else if !isActive && activity.working == 0 {
            parts.append(String(localized: "sin actividad hoy"))
        }
        return parts.joined(separator: ", ")
    }

    /// El detalle que VoiceOver lee después: cuántas sesiones están trabajando. Vacío si ninguna.
    static func projectAccessibilityValue(_ activity: Activity) -> String {
        guard activity.working > 0 else { return "" }
        return activity.working == 1 ? String(localized: "una sesión trabajando") : String(localized: "\(activity.working) sesiones trabajando")
    }

    /// Lo que está pasando, en una línea: «1 necesita permiso · 2 trabajando». Cuenta lo que no viste, así que sin nada
    /// dice «Sin novedades»: en el Inicio puede quedar una en «Tu turno» que ya leíste y no contestaste.
    static func statusLine(_ activity: Activity, isActive: Bool = true) -> String {
        let (attention, failed, pending, working) = (activity.attention, activity.failed, activity.pending, activity.working)
        var parts: [String] = []
        if attention > 0 { parts.append(attention == 1 ? String(localized: "1 necesita permiso") : String(localized: "\(attention) necesitan permiso")) }
        if failed > 0 { parts.append(failed == 1 ? String(localized: "1 se cortó") : String(localized: "\(failed) se cortaron")) }
        if pending > 0 { parts.append(pending == 1 ? String(localized: "1 te espera") : String(localized: "\(pending) te esperan")) }
        if working > 0 { parts.append(String(localized: "\(working) trabajando")) }
        return parts.isEmpty ? (isActive ? String(localized: "Sin novedades") : String(localized: "Sin actividad hoy")) : parts.joined(separator: " · ")
    }

    var body: some View {
        if let text = Self.text(activity) {
            Text(text)
                .font(HiveFont.badge)
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 4.5)
                .frame(minWidth: 16, minHeight: 16)
                // Con algo esperándote, el aro es de permiso, de un corte o de «te espera»: el mismo color que el aro.
                .background(StatusStyle.of(ring: activity.ring).color ?? .secondary, in: Capsule())
                .overlay {
                    if outlined { Capsule().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 2).padding(-2) }
                }
                .fixedSize()
                .accessibilityLabel(Self.accessibilityText(activity) ?? "")
                .transition(.scale.combined(with: .opacity))
        }
    }
}
