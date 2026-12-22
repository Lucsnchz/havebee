import AppKit
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
@Suite("La letra")
struct TypographyTests {
    private static func size(_ text: String, _ font: Font) -> CGSize {
        NSHostingView(rootView: Text(text).font(font).fixedSize()).fittingSize
    }

    /// Dónde hay letras en una zona de una imagen, en puntos: lo que no es del color del fondo.
    private static func ink(_ rep: NSBitmapImageRep, in area: CGRect, background: (CGPoint) -> NSColor) -> CGRect {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        var found = CGRect.null
        for x in stride(from: area.minX, to: area.maxX, by: 1 / scale) {
            for y in stride(from: area.minY, to: area.maxY, by: 1 / scale) {
                let color = WindowBench.color(rep, x, y), empty = background(CGPoint(x: x, y: y))
                let distance = max(abs(color.redComponent - empty.redComponent), abs(color.greenComponent - empty.greenComponent),
                                   abs(color.blueComponent - empty.blueComponent))
                if distance > 0.25 { found = found.union(CGRect(x: x, y: y, width: 1 / scale, height: 1 / scale)) }
            }
        }
        return found
    }

    @Test("Las iniciales entran en los íconos chicos sin bajar de 11 puntos", arguments: [CGFloat(16), 18, 20, 22])
    func initialsFit(tile: CGFloat) {
        // Las más anchas que hay, y otras comunes.
        for initials in ["WW", "MW", "EC", "TI"] {
            let drawn = Self.size(initials, HiveFont.glyph(initials, in: tile))
            #expect(drawn.width <= tile, "\(initials) en \(tile): \(drawn.width)")
            #expect(drawn.height == Self.size(initials, HiveFont.meta).height, "\(initials) en \(tile): \(drawn.height)")
        }
    }

    @Test("En los íconos grandes las iniciales crecen con el ícono")
    func initialsGrow() {
        let rail = Self.size("EC", HiveFont.glyph("EC", in: 40)), header = Self.size("EC", HiveFont.glyph("EC", in: 56))
        #expect(rail.height > Self.size("EC", HiveFont.body).height && header.height > rail.height)
    }

    @Test("Las iniciales se leen en el ícono dibujado, y si las dos no entran va la primera")
    func initialsAreDrawn() async throws {
        // La primera fila no tiene letras: es el fondo contra el que se comparan las demás.
        let names = [" ", "WWW Mercado", "ñandú", "ecommerce", "tienda", "日本", "🚀🚀"], sizes: [CGFloat] = [16, 18, 20, 22, 30, 40]
        let cell: CGFloat = 44
        let icons = VStack(spacing: 0) {
            ForEach(names, id: \.self) { name in
                HStack(spacing: 0) {
                    ForEach(sizes, id: \.self) { size in
                        ProjectTile(project: Project(name: name, path: "/", color: .purple, icon: .initials), size: size)
                            .frame(width: cell, height: cell)
                    }
                }
            }
        }
        let rep = try #require(await Snapshot.render(icons, size: CGSize(width: cell * CGFloat(sizes.count), height: cell * CGFloat(names.count)),
                                                     name: "letra-01-iniciales", defaults: SnapshotDefaults().defaults).first)
        // El alto de una mayúscula de 11 puntos: con «…», o con una letra más chica, no se llega.
        let smallest = NSFont.systemFont(ofSize: HiveFont.Size.smallest).capHeight - 0.5
        for (row, name) in names.enumerated().dropFirst() {
            for (column, size) in sizes.enumerated() {
                let area = CGRect(x: cell * CGFloat(column), y: cell * CGFloat(row), width: cell, height: cell)
                let letters = Self.ink(rep, in: area) { WindowBench.color(rep, $0.x, $0.y - area.minY) }
                #expect(letters.height >= smallest, "\(name) en \(size): \(letters)")
                #expect(letters.width <= size, "\(name) en \(size): \(letters)")
            }
        }
        #expect([16, 18, 20].allSatisfy { HiveFont.initials("日本", in: $0) == "日" } && HiveFont.initials("日本", in: 30) == "日本")
        #expect(sizes.allSatisfy { HiveFont.initials("WM", in: $0) == "WM" && HiveFont.initials("🚀🚀", in: $0) == "🚀" })
    }

    // MARK: - Que no vuelvan los tamaños sueltos

    /// Lo que no puede estar en una vista: un tamaño escrito a mano, un estilo del sistema (`.caption` mide 10 puntos) o
    /// algo que achique la letra. La letra de la terminal la elige el usuario y no pasa por acá.
    private static let loose: [(pattern: String, reason: String)] = [
        (#"\.system\((size:|\.[a-z])"#, "un tamaño suelto"),
        (#"[sS]ystemFont\(ofSize:(?! HiveFont\.Size\.)"#, "un tamaño suelto"),
        (#"(\.font\(|\.font = |\bFont|\? |: )\.(largeTitle|title[23]?|headline|subheadline|body|callout|footnote|caption2?)\b"#, "un estilo del sistema"),
        (#"\.minimumScaleFactor\("#, "una letra que se achica"),
        // El control más chico escribe a 9 puntos; el círculo de espera no tiene letra.
        (#"^(?!.*ProgressView\(\)).*\.controlSize\(\.mini\)"#, "un control con letra de 9 puntos"),
    ]

    private static func problem(in line: String) -> String? {
        guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") else { return nil }
        return loose.first { line.range(of: $0.pattern, options: .regularExpression) != nil }?.reason
    }

    /// Los renglones de cada archivo de la app. Tests/HiveKitTests/TypographyTests.swift → la raíz del paquete.
    private static func sources() throws -> [(name: String, lines: [String])] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = try #require(FileManager.default.enumerator(at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && $0.lastPathComponent != "TerminalPreferences.swift" })
        return try files.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n")) }
    }

    @Test("Toda la letra de las vistas sale de HiveFont, y la de los íconos, de HiveIcon")
    func everyFontIsNamed() throws {
        let files = try Self.sources()
        #expect(files.count > 100)
        for (name, lines) in files {
            // La escala misma se mira aparte.
            let scale = name == "DesignSystem.swift" ? try Self.scale(lines) : 0..<0
            for (index, line) in lines.enumerated() where !scale.contains(index) {
                if let problem = Self.problem(in: line) {
                    Issue.record("\(name):\(index + 1) usa \(problem): elegí uno de HiveFont, o de HiveIcon si es un ícono")
                }
                // El único tamaño con nombre que no llega a 11 es para íconos.
                if line.contains("HiveIcon.mark") {
                    let above = lines[..<index].last { $0.contains("Text(") || $0.contains("Label(") || $0.contains("Image(") }
                    #expect(above?.contains("Image(") == true, "\(name):\(index + 1): HiveIcon.mark es para íconos, no para texto")
                }
            }
        }
    }

    @Test("En la escala no hay letra de menos de 11 puntos")
    func smallestSize() throws {
        let lines = try #require(try Self.sources().first { $0.name == "DesignSystem.swift" }).lines
        let numbers = try lines[Self.scale(lines)].prefix { !$0.hasPrefix("enum HiveIcon") }
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .flatMap { $0.matches(of: #/(?:size: |ofSize: |CGFloat = )([0-9.]+)/#).compactMap { Double($0.1) } }
        #expect(numbers.count >= 6)
        #expect(numbers.allSatisfy { $0 >= 11 }, "\(numbers)")
        #expect(HiveFont.Size.smallest == 11)
    }

    private static func scale(_ lines: [String]) throws -> Range<Int> {
        let start = try #require(lines.firstIndex(of: "// MARK: - Tipografía"))
        return start..<(try #require(lines.firstIndex(of: "// MARK: - Tarjetas")))
    }

    @Test("El cuidado de la letra reconoce lo que busca", arguments: [
        ".font(.system(size: 10.5))", ".font(.system(.callout, design: .monospaced))", ".font(.caption)", ".font(.caption2.monospaced())",
        ".font(small ? .footnote : .body)", "let font = Font.headline", "piece.font = .title3", "view.font = .systemFont(ofSize: 9)",
        "NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)", "Text(name).minimumScaleFactor(0.7)", "Button(title) {}.controlSize(.mini)",
    ])
    func catchesLooseSizes(line: String) {
        #expect(Self.problem(in: line) != nil)
    }

    @Test("El cuidado de la letra deja pasar lo que está bien", arguments: [
        ".font(HiveFont.meta.weight(.semibold))", ".font(selected ? HiveFont.heading : HiveFont.body)", ".font(HiveIcon.mark)",
        ".systemFont(ofSize: HiveFont.Size.body)", "ProgressView().controlSize(.mini)", "/// Los estilos del sistema (`.font(.caption)`) no van.",
        "throw Failure.system(errno)",
    ])
    func acceptsNamedSizes(line: String) {
        #expect(Self.problem(in: line) == nil)
    }
}
