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

    /// Lo que ocupan las letras de un texto con esa letra, para compararlo con lo que dibuja una vista.
    private static func ink(_ text: String, _ font: Font) async throws -> CGSize {
        let sample = Text(text).font(font).fixedSize().padding(20)
        let rep = try #require(await Snapshot.render(sample, size: CGSize(width: 480, height: 60), name: "letra-muestra",
                                                     defaults: SnapshotDefaults().defaults, settle: 0.05).first)
        return ink(rep, in: CGRect(x: 0, y: 0, width: 480, height: 60)) { _ in WindowBench.color(rep, 1, 1) }.size
    }

    /// Las letras de una zona de la imagen son las de ese texto con esa letra.
    private static func expect(_ text: String, _ font: Font, in rep: NSBitmapImageRep, _ area: CGRect,
                               at location: SourceLocation = #_sourceLocation) async throws {
        let drawn = ink(rep, in: area) { _ in WindowBench.color(rep, area.minX, area.minY) }.size
        let expected = try await ink(text, font)
        #expect(abs(drawn.width - expected.width) <= 1 && abs(drawn.height - expected.height) <= 1, "\(text): \(drawn), y va \(expected)",
                sourceLocation: location)
    }

    @Test("El nombre de la rama y el del archivo pesan más que «Cambios», la sección que tienen al lado")
    func panelTitles() async throws {
        let f = try await DiffCommentSheetTests.Fixture(), defaults = SnapshotDefaults().defaults
        let project = try #require(f.store.repoProjects.first), branch = try #require(project.branches.first)
        let panel = try #require(await Snapshot.render(ChangesPanel(project: project, branch: branch).environment(f.store),
                                                       size: CGSize(width: 320, height: 300), name: "letra-02-cambios", defaults: defaults).first)
        try await Self.expect(branch.name, HiveFont.panelTitle, in: panel, CGRect(x: 32, y: 4, width: 120, height: 25))
        try await Self.expect("Cambios", HiveFont.heading, in: panel, CGRect(x: 24, y: 58, width: 120, height: 24))
        let sheet = try #require(await Snapshot.render(DiffSheet(target: f.target).environment(f.store),
                                                       size: CGSize(width: 1060, height: 680), name: "letra-03-diff", defaults: defaults).first)
        try await Self.expect("Cambios", HiveFont.heading, in: sheet, CGRect(x: 4, y: 4, width: 120, height: 24))
        try await Self.expect("Order.php", HiveFont.panelTitle, in: sheet, CGRect(x: 327, y: 4, width: 78, height: 36))
    }

    @Test("«Nueva rama» y «Nueva sesión» llevan el mismo título que las otras hojas")
    func sheetTitles() async throws {
        let store = TestWorld().makeStore(), repo = GitRepo(name: "tienda"), defaults = SnapshotDefaults().defaults
        await store.addProject(at: repo.path)
        let project = try #require(store.repoProjects.first), branch = try #require(project.branches.first)
        let size = CGSize(width: 500, height: 560), area = CGRect(x: 10, y: 8, width: 480, height: 44)
        let newBranch = try #require(await Snapshot.render(NewBranchSheet(projectId: project.id).environment(store),
                                                           size: size, name: "letra-04-nueva-rama", defaults: defaults).first)
        try await Self.expect("Nueva rama en tienda", HiveFont.title, in: newBranch, area)
        let target = NewSessionTarget(branchId: branch.id, kind: .claude)
        let newSession = try #require(await Snapshot.render(NewSessionSheet(target: target).environment(store),
                                                            size: size, name: "letra-05-nueva-sesion", defaults: defaults).first)
        try await Self.expect("Nueva sesión en tienda › \(branch.name)", HiveFont.title, in: newSession, area)
    }

    @Test("Los títulos de sección se dibujan en 13 seminegrita, en minúscula y a color pleno")
    func sectionTitles() async throws {
        let title = "Carpeta principal y worktrees", row = CGSize(width: 300, height: 40)
        let rows = VStack(alignment: .leading, spacing: 0) {
            Group {
                Text(title).font(HiveFont.heading)
                SectionTitle(title)
                DisclosureHeader(title: title, expanded: .constant(true), fillsWidth: false)
            }
            .padding(.leading, 8)
            .frame(width: row.width, height: row.height, alignment: .leading)
        }
        let reps = await Snapshot.render(rows, size: CGSize(width: row.width, height: row.height * 3), name: "letra-06-secciones",
                                         defaults: SnapshotDefaults().defaults)
        #expect(reps.count == 2)
        for rep in reps {
            let background = WindowBench.color(rep, 1, 1)
            // El segundo valor es cuánto se separan del fondo: en gris da bastante menos.
            func letters(_ index: CGFloat, from x: CGFloat) -> (size: CGSize, contrast: Double) {
                let area = CGRect(x: x, y: row.height * index, width: row.width - x, height: row.height)
                let ink = Self.ink(rep, in: area) { _ in background }
                let points = stride(from: ink.minX, to: ink.maxX, by: 0.5).flatMap { x in stride(from: ink.minY, to: ink.maxY, by: 0.5).map { (x, $0) } }
                return (ink.size, points.map { HiveContrast.ratio(WindowBench.color(rep, $0.0, $0.1), on: background) }.max() ?? 0)
            }
            // La flecha del que se pliega ocupa los primeros 18 puntos.
            let expected = letters(0, from: 0)
            for (name, drawn) in [("SectionTitle", letters(1, from: 0)), ("DisclosureHeader", letters(2, from: 24))] {
                #expect(drawn.size == expected.size && abs(drawn.contrast - expected.contrast) < 0.5, "\(name): \(drawn), y va \(expected)")
            }
        }
    }

    @Test("Ninguna vista escribe en mayúsculas sostenidas")
    func noCapitals() throws {
        for file in try Self.sources() where file.isView {
            for (index, line) in file.lines.enumerated() where Self.capitalizes(line) {
                Issue.record("\(file.name):\(index + 1) pasa un texto a mayúsculas: los títulos van en minúscula normal")
            }
        }
        #expect([".textCase(.uppercase)", "Text(title.uppercased())", "Text(title.localizedUppercase)", "label.uppercased(with: .current)",
                 ".font(HiveFont.meta.smallCaps())"].allSatisfy(Self.capitalizes))
        // La primera letra sola sí.
        #expect(!Self.capitalizes("name.prefix(1).uppercased() + name.dropFirst()"))
    }

    private static func capitalizes(_ line: String) -> Bool {
        line.range(of: #"\.uppercase\b|(?<!prefix\(1\))\.uppercased\(|\.localizedUppercase|mallCaps\(\)"#, options: .regularExpression) != nil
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
    private static func sources() throws -> [(name: String, isView: Bool, lines: [String])] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = try #require(FileManager.default.enumerator(at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && $0.lastPathComponent != "TerminalPreferences.swift" })
        return try files.map {
            ($0.lastPathComponent, ["/HiveKit/Views/", "/HiveKit/Services/"].contains(where: $0.path.contains), try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n"))
        }
    }

    @Test("Toda la letra de las vistas sale de HiveFont, y la de los íconos, de HiveIcon")
    func everyFontIsNamed() throws {
        let files = try Self.sources()
        #expect(files.count > 100)
        for (name, _, lines) in files {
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
