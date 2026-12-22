import SwiftUI

/// El fondo que comparten las pestañas, la terminal, la barra de abajo y los paneles de una sesión: una sola
/// superficie, sin marco ni líneas. Lo pone la sesión abierta; el Resumen y el Inicio siguen con el de la ventana.
enum SessionSurface {
    /// Nil con la terminal en un tema distinto al de la app: ahí cada barra queda con su fondo, para que su texto
    /// se lea.
    static func color(theme: TerminalPreferences.Theme, scheme: ColorScheme) -> NSColor? {
        let palette = scheme == .dark ? TerminalPalette.dark : .light
        switch theme {
        case .system: return palette.background
        case .dark, .light: return (theme == .dark) == palette.isDark ? palette.background : nil
        }
    }
}

private struct SessionSurfaceKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

extension EnvironmentValues {
    /// El fondo compartido de la sesión, o nil si acá no hay uno.
    var sessionSurface: Color? {
        get { self[SessionSurfaceKey.self] }
        set { self[SessionSurfaceKey.self] = newValue }
    }
}

private struct SharesSessionSurface: ViewModifier {
    let active: Bool
    @AppStorage(TerminalPreferences.themeKey) private var theme = TerminalPreferences.Theme.system.rawValue
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let color = SessionSurface.color(theme: TerminalPreferences.Theme(rawValue: theme) ?? .system, scheme: colorScheme)
        content.environment(\.sessionSurface, active ? color.map { Color(nsColor: $0) } : nil)
    }
}

private struct SurfaceBackground: ViewModifier {
    @Environment(\.sessionSurface) private var surface

    func body(content: Content) -> some View {
        content.background(surface ?? Color(nsColor: .windowBackgroundColor))
    }
}

extension View {
    /// Lo de adentro es de una sesión (si `active`): comparte el fondo de su terminal.
    func sharesSessionSurface(_ active: Bool = true) -> some View { modifier(SharesSessionSurface(active: active)) }

    /// El fondo compartido de la sesión, o el de la ventana.
    func surfaceBackground() -> some View { modifier(SurfaceBackground()) }
}
