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

    @Test("En el árbol, la sesión, la rama o el proyecto que abriste llevan la misma placa gris, tengas o no el teclado ahí",
          arguments: [NSAppearance.Name.darkAqua, .aqua])
    func openTreeRow(appearance: NSAppearance.Name) async throws {
        let daily = try DailyWorld(), tienda = try #require(daily.store.project(daily.id("tienda")))
        for id in [tienda.id] + tienda.branches.map(\.id) { daily.store.setExpanded(id, true) }
        daily.store.select(nil)
        let bench = try await WindowBench(daily, layout: .tree, appearance: appearance)
        func table(in view: NSView) -> NSTableView? { view as? NSTableView ?? view.subviews.lazy.compactMap(table).first }
        let list = try #require(table(in: bench.host))
        // El color que más se repite en una fila es su fondo.
        func fill(_ row: Int, _ rep: NSBitmapImageRep) -> String {
            let rect = list.convert(list.rect(ofRow: row), to: nil), top = rep.size.height - rect.maxY
            var count: [String: Int] = [:]
            for x in stride(from: rect.maxX - 120, to: rect.maxX - 20, by: 1) {
                for y in stride(from: top + 6, to: top + rect.height - 6, by: 1) { count[Self.text(WindowBench.color(rep, x, y)), default: 0] += 1 }
            }
            return count.max { $0.value < $1.value }!.key
        }
        // Los dos fijados, el divisor, «tienda», «main» y sus sesiones.
        for (item, row) in [(SidebarItem.project(tienda.id), 3), (.branch(tienda.branches[0].id), 4), (.session(daily.id(DailyWorld.idle)), 6)] {
            daily.store.select(item)
            for focused in [true, false] {
                bench.window.makeFirstResponder(focused ? list : nil)
                try await bench.pause(200)
                let rep = try bench.image()
                #expect(list.selectedRow == row && list.selectionHighlightStyle == .none)
                let plate = fill(row, rep), channels = plate.split(separator: ",").compactMap { Int($0) }
                #expect(plate == fill(3, rep) && plate != fill(7, rep), "\(row): \(plate), \(fill(3, rep)), \(fill(7, rep))")
                #expect(channels.max()! - channels.min()! < 6, "\(plate)")
            }
        }
        try bench.snapshot("diseno-12-arbol-abierta\(appearance == .darkAqua ? "" : "-claro")")
    }

    /// Las barras a las que les toca el fondo compartido, en una ventana de 1920 x 1000: la de herramientas, las
    /// pestañas, la terminal y la de abajo. Donde no hay ningún botón ni texto.
    private static let bars: [(name: String, x: CGFloat, y: CGFloat)] = [
        ("herramientas", 800, 20), ("pestañas", 1800, 48), ("terminal", 1000, 500), ("abajo", 1600, 990),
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

    @Test("Al volver de la vista compacta, el árbol no repite filas y elegir una sesión no cierra la app")
    func backToTree() async throws {
        let daily = try DailyWorld()
        let tienda = try #require(daily.store.project(daily.id("tienda")))
        for id in [tienda.id] + tienda.branches.map(\.id) { daily.store.setExpanded(id, true) }
        let bench = try await WindowBench(daily, layout: .tree)
        func table(in view: NSView) -> NSTableView? { view as? NSTableView ?? view.subviews.lazy.compactMap(table).first }
        for _ in 0..<2 {
            bench.defaults.set("compact", forKey: "layout")
            try await bench.pause(300)
            bench.defaults.set("tree", forKey: "layout")
            try await bench.pause(500)
            let list = try #require(table(in: bench.host))
            #expect(list.numberOfRows == 16 && list.subviews.count { $0 is NSTableRowView } == 16)
            for name in [DailyWorld.idle, DailyWorld.working] {
                daily.store.select(.session(daily.id(name)))
                try await bench.pause(150)
            }
        }
        #expect(daily.store.selection == .session(daily.id(DailyWorld.working)))
        try bench.snapshot("diseno-13-vuelta-al-arbol")
    }
}
