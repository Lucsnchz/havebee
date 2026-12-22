import AppKit
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
@Suite("Diseño: la ventana entera", .serialized)
struct DisenoViewTests {
    @Test("Capturas a 1920, en claro y en oscuro")
    func pictures() async throws {
        let daily = try DailyWorld()
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, ""), (.aqua, "-claro")] {
            daily.open(DailyWorld.working)
            try await WindowBench(daily, appearance: appearance).snapshot("diseno-01-sesion\(suffix)")
            try await WindowBench(daily, appearance: appearance, panel: "history").snapshot("diseno-02-historial\(suffix)")
            try await WindowBench(daily, layout: .tree, appearance: appearance).snapshot("diseno-03-arbol\(suffix)")
            daily.store.select(.project(daily.id("tienda")))
            try await WindowBench(daily, appearance: appearance).snapshot("diseno-04-resumen\(suffix)")
            daily.store.select(nil)
            try await WindowBench(daily, appearance: appearance).snapshot("diseno-05-inicio\(suffix)")
        }
    }

    @Test("Lo que flota, con cada material, sobre una terminal oscura y una clara")
    func floatingPieces() async {
        let chip = HStack(spacing: 6) {
            Image(systemName: "arrow.down").foregroundStyle(Theme.accent)
            Text("2 mensajes nuevos")
        }.font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).padding(.vertical, 7)
        let toast = HStack(spacing: 10) {
            Text("Archivaste «Claude 2»")
            Text("Deshacer").fontWeight(.semibold).foregroundStyle(Theme.accent)
        }.font(.system(size: 12.5)).padding(.horizontal, 16).padding(.vertical, 9)
        let reps = await Snapshot.render(VStack(spacing: 14) {
            ForEach(FloatingMaterial.allCases, id: \.self) { material in
                HStack(spacing: 20) {
                    chip.modifier(FloatingSurface(material: material, shape: Capsule()))
                    toast.modifier(FloatingSurface(material: material, shape: Capsule(), dark: true))
                }
            }
        }.padding(20).background(Color(nsColor: TerminalTheme.background)),
        size: CGSize(width: 480, height: 190), name: "diseno-07-flotantes", defaults: SnapshotDefaults().defaults)
        #expect(reps.count == 2 && reps.allSatisfy { Snapshot.distinctColors($0) > 3 })
    }

    @Test("El fondo compartido sale del tema de la terminal, y solo si coincide con el de la app")
    func surfaceColor() {
        let dark = TerminalPalette.dark.background, light = TerminalPalette.light.background
        #expect(SessionSurface.color(theme: .system, scheme: .dark) == dark && SessionSurface.color(theme: .system, scheme: .light) == light)
        #expect(SessionSurface.color(theme: .dark, scheme: .dark) == dark && SessionSurface.color(theme: .light, scheme: .light) == light)
        #expect(SessionSurface.color(theme: .dark, scheme: .light) == nil && SessionSurface.color(theme: .light, scheme: .dark) == nil)
    }

    /// Las barras a las que les toca el fondo compartido, en una ventana de 1920 x 1000: la de herramientas, las
    /// pestañas, la terminal y la de abajo.
    private static let bars: [(name: String, x: CGFloat, y: CGFloat)] = [
        ("herramientas", 1600, 20), ("pestañas", 1800, 48), ("terminal", 1000, 500), ("abajo", 1600, 990),
    ]

    private func colors(_ daily: DailyWorld, _ appearance: NSAppearance.Name, theme: TerminalPreferences.Theme = .system,
                        panel: String = "", name: String? = nil) async throws -> [String: String] {
        let bench = try await WindowBench(daily, appearance: appearance, panel: panel, theme: theme)
        let rep = try name.map { try bench.snapshot($0) } ?? bench.image()
        return Dictionary(uniqueKeysWithValues: Self.bars.map { bar in
            (bar.name, Self.text(WindowBench.color(rep, bar.x, bar.y)))
        })
    }

    private static func text(_ color: NSColor) -> String {
        [color.redComponent, color.greenComponent, color.blueComponent].map { String(Int(($0 * 255).rounded())) }.joined(separator: ",")
    }

    @Test("Con una sesión abierta, las barras y la terminal son una sola superficie; el Resumen y el Inicio siguen con su fondo",
          arguments: [NSAppearance.Name.darkAqua, .aqua])
    func sharedSurface(appearance: NSAppearance.Name) async throws {
        let daily = try DailyWorld()
        let session = try await colors(daily, appearance)
        #expect(Set(session.values).count == 1, "\(session)")
        // También con un panel al lado: el punto de abajo cae en él.
        let history = try await colors(daily, appearance, panel: "history")
        #expect(history == session)

        daily.store.select(.project(daily.id("tienda")))
        let overview = try await colors(daily, appearance)
        daily.store.select(nil)
        let home = try await colors(daily, appearance)
        #expect(Set(overview.values).count == 1 && overview == home && overview["pestañas"] != session["pestañas"], "\(overview) \(home)")
    }

    @Test("Con la terminal en un tema distinto al de la app, las barras quedan con el suyo", arguments: [NSAppearance.Name.darkAqua, .aqua])
    func mismatchedTheme(appearance: NSAppearance.Name) async throws {
        let daily = try DailyWorld()
        // Una que ya tiene su terminal: su fondo lo pone ella.
        daily.open(DailyWorld.pending)
        #expect(daily.store.runtimes[daily.id(DailyWorld.pending)]?.terminal != nil)
        let dark = appearance == .darkAqua
        let mixed = try await colors(daily, appearance, theme: dark ? .light : .dark, name: "diseno-06-otro-tema\(dark ? "" : "-claro")")
        daily.store.select(.project(daily.id("tienda")))
        let window = try await colors(daily, appearance)
        for bar in ["pestañas", "herramientas", "abajo"] { #expect(mixed[bar] == window[bar], "\(bar): \(mixed) \(window)") }
        // La terminal, con el tema que pide el ajuste, y no el de la app.
        let palette = dark ? TerminalPalette.light : .dark
        #expect(mixed["terminal"] == Self.text(HiveContrast.resolve(palette.background, in: appearance)))
    }

    @Test("El cartelito del riel se lee sobre una terminal con el tema contrario al de la app, también de vidrio",
          arguments: [NSAppearance.Name.darkAqua, .aqua])
    func labelOverOtherTheme(appearance: NSAppearance.Name) async throws {
        await SharedMouse.take()
        defer { SharedMouse.release() }
        let daily = try DailyWorld(), dark = appearance == .darkAqua
        daily.open(DailyWorld.pending)
        // El vidrio no sale en las capturas: queda solo lo que Havebee pone encima, que es el peor caso.
        let bench = try await WindowBench(daily, appearance: appearance, theme: dark ? .light : .dark, material: .glass)
        try await bench.hover(NSPoint(x: 36, y: bench.host.bounds.height - 160))
        try await bench.pause(250)
        let rep = try bench.snapshot("diseno-11-nombre-otro-tema\(dark ? "" : "-claro")")
        // El renglón de abajo, en gris: «1 necesita permiso».
        let line = CGRect(x: 92, y: 164, width: 90, height: 12)
        let background = WindowBench.color(rep, 84, line.midY)
        let colors = stride(from: line.minX, to: line.maxX, by: 0.5).flatMap { x in
            stride(from: line.minY, to: line.maxY, by: 0.5).map { WindowBench.color(rep, x, $0) }
        }
        // Menos que el 4,5 de los colores (`ContrastTests`): los trazos finos salen suavizados.
        #expect(colors.map { HiveContrast.ratio($0, on: background) }.max()! >= 3)
    }
}
