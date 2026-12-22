import AppKit
import HiveCore
import SwiftUI

// MARK: - Colores

/// Colores de Hive. Hay un solo acento: miel en oscuro y un ámbar más oscuro en claro, para que
/// el texto en acento se lea (contraste ≥ 4,5) sobre blanco y también sobre las tarjetas, con el
/// mouse encima incluido. Los rellenos usan `accentFill`, que es miel en las dos apariencias.
///
/// El naranja (`attention`) y el verde (`pending`) son solo de los estados de las sesiones. Para lo
/// demás hay tokens propios: `running` (un comando corriendo), `danger` (errores, fallas, detener),
/// `info` (avisos neutros) y `secondaryText` (datos en gris que hay que poder leer).
enum Theme {
    /// Acento como NSColor dinámico (cambia solo con la apariencia). Es para texto, bordes y trazos.
    static let accentNSColor = dynamicNSColor(light: srgb(0x8F5F00),
                                              dark: NSColor(srgbRed: 0.96, green: 0.72, blue: 0.24, alpha: 1))
    static let accent = Color(nsColor: accentNSColor)

    /// Relleno con el acento (botón principal, círculos de pasos, selección): miel también en claro,
    /// donde el ámbar de texto se veía marrón.
    static let accentFillNSColor = dynamicNSColor(light: srgb(0xE8A92A),
                                                  dark: NSColor(srgbRed: 0.96, green: 0.72, blue: 0.24, alpha: 1))
    static let accentFill = Color(nsColor: accentFillNSColor)

    /// Texto sobre `accentFill`: negro suave en las dos apariencias (más de 8:1).
    static let onAccentFillNSColor = NSColor(white: 0, alpha: 0.85)
    static let onAccentFill = Color(nsColor: onAccentFillNSColor)

    /// Texto sobre un globito de estado (naranja, verde o el acento de texto): negro suave en oscuro,
    /// blanco en claro.
    static let onAccentNSColor = dynamicNSColor(light: .white, dark: NSColor(white: 0, alpha: 0.85))
    static let onAccent = Color(nsColor: onAccentNSColor)

    /// Necesita permiso: naranja (más oscuro en claro para que se lea como texto).
    static let attentionNSColor = dynamicNSColor(light: srgb(0xB54708), dark: .systemOrange)
    static let attention = Color(nsColor: attentionNSColor)

    /// Te espera y no la viste: verde (más oscuro en claro, para que se lea también sobre una tarjeta).
    static let pendingNSColor = dynamicNSColor(light: srgb(0x187A34), dark: .systemGreen)
    static let pending = Color(nsColor: pendingNSColor)

    /// Avisos neutros (información, sin nada urgente): azul que se lee en claro y en oscuro.
    static let infoNSColor = dynamicNSColor(light: srgb(0x1A5FB4), dark: srgb(0x4DA3FF))
    static let info = Color(nsColor: infoNSColor)

    /// Un comando corriendo (servidor, tests…). Azul, para no confundirlo con el verde de «te espera».
    static let runningNSColor = infoNSColor
    static let running = Color(nsColor: runningNSColor)

    /// Errores, fallas y detener: rojo oscurecido en claro (como el naranja) y más suave en oscuro.
    static let dangerNSColor = dynamicNSColor(light: srgb(0xB42318), dark: srgb(0xFF6961))
    static let danger = Color(nsColor: dangerNSColor)

    /// Texto secundario que da un dato (fechas, rutas, rama, autor, comando): como el gris
    /// secundario del sistema, pero un poco más oscuro en claro para llegar a 4,5 sobre las tarjetas.
    /// `.tertiary` queda para separadores e íconos de adorno.
    static let secondaryTextNSColor = dynamicNSColor(light: NSColor(white: 0, alpha: 0.58), dark: NSColor(white: 1, alpha: 0.55))
    static let secondaryText = Color(nsColor: secondaryTextNSColor)

    /// Lo que tenés abierto (el proyecto, el Inicio): gris, para que los colores queden solo para los
    /// estados. Se nota tanto como el miel que reemplazó, que era el mismo de «trabajando».
    static let selectionNSColor = dynamicNSColor(light: NSColor(white: 0, alpha: 0.62), dark: NSColor(white: 1, alpha: 0.78))
    static let selection = Color(nsColor: selectionNSColor)
    static let selectionFillNSColor = dynamicNSColor(light: NSColor(white: 0, alpha: 0.11), dark: NSColor(white: 1, alpha: 0.2))
    static let selectionFill = Color(nsColor: selectionFillNSColor)

    /// Un NSColor que elige el valor según la apariencia (claro u oscuro, también en alto contraste).
    static func dynamicNSColor(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    /// Color sRGB a partir de un hex 0xRRGGBB.
    static func srgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    /// Un color que cambia con la apariencia: `light` en modo claro y `dark` en oscuro.
    static func dynamic(light: Color, dark: Color) -> Color {
        Color(nsColor: Theme.dynamicNSColor(light: NSColor(light), dark: NSColor(dark)))
    }
}

/// Contraste WCAG 2 entre colores (para los tests de legibilidad).
enum HiveContrast {
    /// Resuelve un color (dinámico o no) en una apariencia y lo pasa a sRGB.
    static func resolve(_ color: NSColor, in appearance: NSAppearance.Name) -> NSColor {
        var resolved = color
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return resolved
    }

    /// Luminancia relativa (0 negro, 1 blanco).
    static func luminance(_ color: NSColor) -> Double {
        let c = color.usingColorSpace(.sRGB) ?? color
        func channel(_ v: CGFloat) -> Double {
            let v = Double(v)
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(c.redComponent) + 0.7152 * channel(c.greenComponent) + 0.0722 * channel(c.blueComponent)
    }

    /// Mezcla un color con transparencia sobre un fondo opaco.
    static func composite(_ color: NSColor, over background: NSColor) -> NSColor {
        let c = color.usingColorSpace(.sRGB) ?? color
        let b = background.usingColorSpace(.sRGB) ?? background
        let a = c.alphaComponent
        return NSColor(srgbRed: c.redComponent * a + b.redComponent * (1 - a),
                       green: c.greenComponent * a + b.greenComponent * (1 - a),
                       blue: c.blueComponent * a + b.blueComponent * (1 - a), alpha: 1)
    }

    /// Relación de contraste (1 a 21) de un color sobre un fondo opaco.
    static func ratio(_ foreground: NSColor, on background: NSColor) -> Double {
        let fg = luminance(composite(foreground, over: background))
        let bg = luminance(background)
        return (max(fg, bg) + 0.05) / (min(fg, bg) + 0.05)
    }
}

// MARK: - Tipografía

/// La escala de letra de Hive. Todo texto sale de acá y ninguno baja de 11 puntos: en un monitor sin Retina, más chica
/// se ve borrosa. Los estilos del sistema no sirven para eso (`.caption` mide 10). TypographyTests lo cuida.
enum HiveFont {
    /// Los puntos, para lo que mide o dibuja AppKit.
    enum Size {
        static let title: CGFloat = 20
        static let body: CGFloat = 13
        static let secondary: CGFloat = 12
        static let smallest: CGFloat = 11
    }

    /// El saludo del Inicio y de la bienvenida.
    static let welcome = Font.system(size: 26, weight: .bold)
    /// El nombre de la pantalla o de la hoja.
    static let title = Font.system(size: Size.title, weight: .bold)
    /// La frase debajo del saludo y lo que escribís en el buscador.
    static let lead = Font.system(size: 15)
    /// La rama del panel de cambios y el archivo del diff: un paso arriba de «Cambios», la sección que tienen al lado.
    static let panelTitle = Font.system(size: 15, weight: .semibold)
    /// El título de una sección o de un aviso.
    static let heading = Font.system(size: Size.body, weight: .semibold)
    /// El nombre de una tarjeta o de una fila: más fino que el título de la sección en la que está.
    static let name = Font.system(size: Size.body, weight: .medium)
    static let body = Font.system(size: Size.body)
    static let secondary = Font.system(size: Size.secondary)
    static let meta = Font.system(size: Size.smallest)
    /// Código, y rutas que están solas en su renglón.
    static let mono = Font.system(size: Size.secondary, design: .monospaced)
    /// La ruta o el comando debajo de un nombre.
    static let monoMeta = Font.system(size: Size.smallest, design: .monospaced)
    /// Un código para leer o copiar a mano: el de vincular una computadora y el de recuperación.
    static let code = Font.system(size: Size.title, weight: .semibold, design: .monospaced)
    /// El número de un globito.
    static let badge = Font.system(size: Size.smallest, weight: .heavy, design: .rounded).monospacedDigit()

    /// Las letras adentro de un ícono de `size` puntos: las iniciales de un proyecto o el tipo de un archivo. Crecen con
    /// él; en uno chico se angostan, porque a 11 puntos dos letras comunes no entran.
    static func glyph(_ text: String, in size: CGFloat) -> Font {
        guard size * 0.42 < Size.smallest else { return .system(size: size * 0.42, weight: .heavy, design: .rounded) }
        let condensed = NSFont.systemFont(ofSize: Size.smallest, weight: .bold, width: .condensed)
        let fits = (text as NSString).size(withAttributes: [.font: condensed]).width <= size - 2
        return .system(size: Size.smallest, weight: .bold).width(fits ? .condensed : .compressed)
    }

    /// Las iniciales que van en un ícono de `size` puntos: las dos, o solo la primera si ni angostas entran (dos letras
    /// chinas en un ícono chico, dos emojis).
    static func initials(_ text: String, in size: CGFloat) -> String {
        let font = size * 0.42 < Size.smallest ? NSFont.systemFont(ofSize: Size.smallest, weight: .bold, width: .compressed)
            : .systemFont(ofSize: size * 0.42, weight: .heavy)
        return (text as NSString).size(withAttributes: [.font: font]).width <= size ? text : String(text.prefix(1))
    }
}

/// Los tamaños de los íconos que van solos. Uno al lado de un texto lleva la letra de ese texto.
enum HiveIcon {
    /// Flechitas, ✕ y tildes.
    static let mark = Font.system(size: 9, weight: .bold)
    /// Un botón sin texto, o el comienzo de un renglón.
    static let button = Font.system(size: 15)
    /// El de un encabezado, de un aviso o de una grilla para elegir.
    static let header = Font.system(size: 20)
    /// El dibujo de una pantalla vacía o de presentación.
    static let hero = Font.system(size: 28)

    /// El que va dentro de un dibujo que cambia de tamaño (el ícono de un proyecto, un estado).
    static func scaled(_ size: CGFloat) -> Font { .system(size: size) }
}

// MARK: - Tarjetas

/// Fondo y borde comunes de las tarjetas. Con `interactive`, se aclara al pasar el mouse; con
/// `dashed`, es la tarjeta punteada de «agregar» (sin relleno hasta que pasás el mouse).
struct HiveCard: ViewModifier {
    static let cardRadius: CGFloat = 12
    static let rowRadius: CGFloat = 10
    /// Cuánto se tiñe el fondo. Con más, el texto del mismo color no se lee (ver ContrastTests): con el
    /// mouse encima se marca el borde.
    static let tintFill = 0.12
    /// Grilla común de tarjetas: columnas de 260 pt como mínimo, alineadas arriba.
    static let gridColumns = [GridItem(.adaptive(minimum: 260), spacing: 12, alignment: .top)]

    var interactive = false
    var dashed = false
    var radius: CGFloat = HiveCard.cardRadius
    /// Borde de estado (ej. verde si te espera); reemplaza al borde neutro.
    var border: Color?
    /// Tiñe el fondo y el borde (ej. naranja si pide permiso).
    var tint: Color?
    @State private var hovering = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let hover = interactive && hovering
        let fill: Double = dashed ? (hover ? 0.045 : 0) : (hover ? 0.075 : 0.045)
        let stroke: Double = dashed ? (hover ? 0.26 : 0.18) : (hover ? 0.16 : 0.08)
        content
            .background(tint?.opacity(Self.tintFill) ?? Color.primary.opacity(fill), in: shape)
            .overlay {
                shape.strokeBorder(border ?? tint?.opacity(hover ? 1 : 0.7) ?? Color.primary.opacity(stroke),
                                   style: StrokeStyle(lineWidth: 1, dash: dashed ? [5, 4] : []))
            }
            .contentShape(shape)
            .onHover { inside in
                if interactive { hovering = inside }
            }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

extension View {
    func hiveCard(interactive: Bool = false, dashed: Bool = false, radius: CGFloat = HiveCard.cardRadius, border: Color? = nil,
                  tint: Color? = nil) -> some View {
        modifier(HiveCard(interactive: interactive, dashed: dashed, radius: radius, border: border, tint: tint))
    }

    /// Tarjeta neutra (se mantiene por compatibilidad: es `.hiveCard()`).
    func cardBackground() -> some View { hiveCard() }
}

// MARK: - Lo que flota

/// El fondo de lo que flota sobre lo demás (avisos, la cápsula de comandos, el nombre en el riel).
enum FloatingMaterial: CaseIterable {
    /// Vidrio de macOS 26: trae su sombra.
    case glass
    /// El material translúcido de antes, con borde y sombra.
    case translucent
    /// Con «Reducir transparencia»: un color parejo.
    case opaque

    static func current(reduceTransparency: Bool) -> FloatingMaterial {
        if reduceTransparency { return .opaque }
        if #available(macOS 26, *) { return .glass }
        return .translucent
    }
}

struct FloatingSurface<S: InsettableShape>: ViewModifier {
    let material: FloatingMaterial
    let shape: S
    /// Siempre oscuro, como un HUD: en claro, el «Deshacer» miel no se leía sobre blanco.
    var dark = false

    /// Debajo del texto, sobre el vidrio: el vidrio toma la claridad de lo que tiene atrás y el texto la de la app,
    /// así que con la terminal en otro tema no se leía. En oscuro es gris y no negro, para despegarse de ella.
    static var veil: NSColor { Theme.dynamicNSColor(light: NSColor(white: 0.95, alpha: 0.88), dark: NSColor(white: 0.13, alpha: 0.88)) }

    func body(content: Content) -> some View {
        switch material {
        case .glass:
            if #available(macOS 26, *) {
                // Atrás y no alrededor: adentro del vidrio, el sistema le cambia el color al texto.
                bordered(content.background(Color(nsColor: Self.veil), in: shape)
                    .background { Color.clear.glassEffect(.regular, in: shape) })
            }
        case .translucent: shadowed(bordered(content.background(.regularMaterial, in: shape)))
        case .opaque: shadowed(bordered(content.background(Color(nsColor: .controlBackgroundColor), in: shape)))
        }
    }

    private func bordered(_ content: some View) -> some View {
        content.overlay(shape.strokeBorder(Color.primary.opacity(material == .opaque ? 0.3 : 0.12)))
            .modifier(DarkScheme(active: dark))
    }

    private func shadowed(_ content: some View) -> some View {
        content.shadow(color: .black.opacity(0.25), radius: 8, y: 2)
    }
}

private struct DarkScheme: ViewModifier {
    let active: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.environment(\.colorScheme, active ? .dark : scheme)
    }
}

private struct HiveFloating<S: InsettableShape>: ViewModifier {
    let shape: S
    let dark: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.floatingMaterial) private var material

    func body(content: Content) -> some View {
        content.modifier(FloatingSurface(material: material ?? .current(reduceTransparency: reduceTransparency), shape: shape, dark: dark))
    }
}

private struct FloatingMaterialKey: EnvironmentKey {
    static let defaultValue: FloatingMaterial? = nil
}

extension EnvironmentValues {
    /// El fondo de lo que flota. nil usa el del sistema; los tests de vistas lo fijan, porque el vidrio no
    /// sale en las capturas.
    var floatingMaterial: FloatingMaterial? {
        get { self[FloatingMaterialKey.self] }
        set { self[FloatingMaterialKey.self] = newValue }
    }
}

extension View {
    /// Fondo de algo que flota sobre lo demás. `dark`: siempre oscuro.
    func hiveFloating(in shape: some InsettableShape = Capsule(), dark: Bool = false) -> some View {
        modifier(HiveFloating(shape: shape, dark: dark))
    }
}

extension AnyTransition {
    /// Aparece deslizándose desde un borde; con «Reducir movimiento», en su lugar.
    static func floating(from edge: Edge, reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }
}

// MARK: - Botones

/// Botón principal con el acento: texto negro suave sobre miel, en claro y en oscuro. Es también el
/// del botón de Return de cada hoja: el botón por defecto de macOS se pinta con el `.tint` de la
/// ventana (el ámbar de texto, marrón como relleno) o con el azul del sistema, nunca con el miel.
struct HiveProminentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HiveProminentLabel(configuration: configuration)
    }

    /// Deshabilitado va en gris, como el botón por defecto de macOS: el miel transparente se veía
    /// marrón en oscuro, como si se pudiera tocar.
    static let disabledFillNSColor = Theme.dynamicNSColor(light: NSColor(white: 0, alpha: 0.06), dark: NSColor(white: 1, alpha: 0.08))

    /// Relleno del botón: miel (un poco más claro mientras se aprieta) o gris si está deshabilitado.
    static func fill(enabled: Bool, pressed: Bool) -> Color {
        enabled ? Theme.accentFill.opacity(pressed ? 0.8 : 1) : Color(nsColor: disabledFillNSColor)
    }
}

private struct HiveProminentLabel: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        let small = controlSize == .small || controlSize == .mini
        configuration.label
            .font(small ? HiveFont.meta.weight(.semibold) : HiveFont.heading)
            .foregroundStyle(isEnabled ? Theme.onAccentFill : Color(nsColor: .disabledControlTextColor))
            .padding(.horizontal, small ? 8 : 12)
            .padding(.vertical, small ? 3 : 5)
            .background(HiveProminentButtonStyle.fill(enabled: isEnabled, pressed: configuration.isPressed),
                        in: RoundedRectangle(cornerRadius: small ? 5 : 7, style: .continuous))
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == HiveProminentButtonStyle {
    static var hiveProminent: HiveProminentButtonStyle { HiveProminentButtonStyle() }
}

// MARK: - Secciones

/// Título de sección: 13 seminegrita, a color pleno y sin mayúsculas sostenidas.
struct SectionTitle: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(HiveFont.heading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// El título de una hoja con formulario. Va afuera: el de la primera sección mide lo mismo que los otros.
struct SheetTitle: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(HiveFont.title)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.horizontal, .top], 20)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Sección de una vista de detalle: título y, opcionalmente, algo a la derecha (ej. «Agregar»).
struct DetailSection<Trailing: View, Content: View>: View {
    let title: String
    let trailing: Trailing
    let content: Content

    init(_ title: String, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SectionTitle(title)
                Spacer(minLength: 8)
                trailing
            }
            .frame(minHeight: 20)
            content
        }
    }
}

extension DetailSection where Trailing == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(title, trailing: { EmptyView() }, content: content)
    }
}

/// Encabezado plegable con chevron (Preparados / Cambios, Archivadas…).
struct DisclosureHeader: View {
    let title: String
    var count: Int?
    @Binding var expanded: Bool
    /// Ocupa todo el ancho, con la cantidad a la derecha (en listas); si no, la cantidad va al lado.
    var fillsWidth = true

    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(HiveIcon.mark)
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 12)
                Text(title)
                    .font(HiveFont.heading)
                if fillsWidth { Spacer(minLength: 4) }
                if let count {
                    Text("\(count)")
                        .font(HiveFont.meta.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)\(count.map { ", \($0)" } ?? "")")
        .accessibilityValue(expanded ? "Expandido" : "Contraído")
    }
}

/// Aviso destacado con ícono, texto y una acción opcional.
struct Callout: View {
    let icon: String
    let color: Color
    let title: String
    let text: String
    var action: (String, () -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(HiveIcon.header)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(HiveFont.heading)
                Text(text)
                    .font(HiveFont.secondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let action {
                Button(action.0, action: action.1)
            }
        }
        .padding(12)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: HiveCard.rowRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Ruta en monoespaciada chica, abreviada con «~» y cortada por el principio (lo que importa es
/// la carpeta final). El botón de copiar aparece al pasar el mouse.
struct CopyablePath: View {
    let path: String
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(path.tildePath)
                .font(HiveFont.mono)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .truncationMode(.head)
                .textSelection(.enabled)
                .help(path)
            Button {
                ExternalApps.copyToPasteboard(path)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(HiveFont.meta)
            }
            .buttonStyle(.borderless)
            .help("Copiar ruta")
            .accessibilityLabel("Copiar ruta")
            .opacity(hovering ? 1 : 0)
        }
        .onHover { hovering = $0 }
    }
}

// MARK: - Texto

extension String {
    /// La ruta con «~» en lugar de la carpeta personal.
    var tildePath: String { (self as NSString).abbreviatingWithTildeInPath }
}

// MARK: - Fecha de referencia

private struct HiveNowKey: EnvironmentKey {
    static let defaultValue: Date? = nil
}

extension EnvironmentValues {
    /// «Ahora» para las fechas relativas. nil usa el reloj real; los tests de vistas lo fijan para
    /// que las capturas no cambien día a día.
    var hiveNow: Date? {
        get { self[HiveNowKey.self] }
        set { self[HiveNowKey.self] = newValue }
    }
}

enum RelativeTime {
    /// «hace 5 minutos», «ayer»… relativo a `now`. `short`: «hace 5 min».
    static func string(_ date: Date, relativeTo now: Date, short: Bool = false) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = AppLanguage.locale
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = short ? .short : .full
        return formatter.localizedString(for: date, relativeTo: now)
    }

    /// Tiempo transcurrido como «2:14» o «1:02:09».
    static func elapsed(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }
}
