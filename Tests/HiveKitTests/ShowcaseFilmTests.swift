import AppKit
import Foundation
import HiveCore
@testable import SwiftTerm
import Testing
@testable import HiveKit

/// El video corto para mostrar Havebee, con lo mismo inventado que las imágenes. No es una prueba: corre solo con
/// `HIVE_SHOWCASE=<carpeta>`. Deja los cuadros y un guion; el video lo arma `scripts/video.swift` (ver `scripts/imagenes.sh`).
@MainActor
@Suite("Video para mostrar Havebee", .serialized, .enabled(if: ProcessInfo.processInfo.environment["HIVE_SHOWCASE"] != nil))
struct ShowcaseFilmTests {
    @Test("Un permiso desde el Inicio, una sesión con sus cambios y dos agentes a la vez")
    func film() async throws {
        let scene = try ShowcaseWorld(), film = try Film(scene)

        // El Inicio: qué hace cada uno, y un permiso que se contesta ahí mismo.
        await scene.store.refreshGitNow()
        scene.store.select(nil)
        try await film.open()
        film.say("Todos tus agentes, de un vistazo", "All your agents at a glance")
        film.point(1000, 560)
        try film.shoot(for: 2.4)
        film.say("Contestá permisos sin cambiar de ventana", "Answer permissions without switching windows")
        film.look(at: CGPoint(x: 330, y: 290), zoom: 1.7)
        film.point(ShowcaseWorld.say(245, 226), 363, after: 1.5, click: true)
        film.wait(1.6)
        scene.store.runtimes[scene.id(.push)]?.permissionOffers = []
        scene.set(.push, .working, doing: ShowcaseWorld.say("Corriendo las migraciones", "Running the migrations"))
        try await film.settle()
        try film.shoot(for: 1.1, fade: true)
        film.look(at: nil)
        film.wait(1)

        // Una sesión: Claude trabaja y los cambios quedan al lado.
        film.say("Cada uno en su proyecto, con los cambios al lado", "Each in its own project, with its changes alongside")
        film.point(590, 330, after: 0.7, click: true)
        film.wait(0.8)
        scene.open(.stock)
        try await film.open(panel: "changes", showing: [.stock])
        try await film.type(.stock, ShowcaseWorld.claude, from: 1, pace: 0.16)
        film.wait(0.7)

        // Dos a la vez.
        film.say("Y dos a la vez", "And two at once")
        scene.store.viewBeside(scene.id(.tests))
        scene.open(.stock)
        scene.set(.tests, .working, doing: ShowcaseWorld.say("Corriendo los tests de pagos", "Running the payment tests"))
        try await film.open(showing: [.stock, .tests])
        film.write(.stock, ShowcaseWorld.claude)
        try await film.type(.tests, ShowcaseWorld.codex, from: 1, pace: 0.26)
        scene.set(.tests, .waiting)
        try await film.settle()
        try film.shoot(for: 1.4)
        try film.finish()
    }
}

/// Los cuadros de la ventana y en qué momento va cada cosa.
@MainActor
final class Film {
    struct Script: Codable {
        struct Shot: Codable { var at: Double, file: String, fades: Bool }
        struct Title: Codable { var at: Double, text: String }
        struct Pointer: Codable { var at: Double, x: Double, y: Double, clicks: Bool }
        struct Camera: Codable { var at: Double, x: Double, y: Double, zoom: Double }
        var width: Double, height: Double, length = 0.0
        var shots: [Shot] = [], titles: [Title] = [], pointers: [Pointer] = [], cameras: [Camera] = []
        var ending: [String] = []
    }

    static let size = CGSize(width: 1280, height: 760)
    private let scene: ShowcaseWorld, folder: URL
    private var script = Script(width: size.width, height: size.height), window: NSWindow?, now = 0.0, isNew = false

    init(_ scene: ShowcaseWorld) throws {
        self.scene = scene
        ShowcaseWorld.useAppIcon()
        folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HIVE_SHOWCASE"]))
            .appendingPathComponent(ShowcaseWorld.say("es", "en"))
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Una ventana nueva con lo elegido. Una terminal que se muestra por primera vez entra recién en la segunda ventana.
    func open(panel: String = "", showing chats: [ShowcaseWorld.Chat] = []) async throws {
        try await openOnce(panel: panel)
        if chats.contains(where: { scene.store.runtimes[scene.id($0)]?.terminal?.window !== window }) { try await openOnce(panel: panel) }
        for chat in chats { #expect(scene.store.runtimes[scene.id(chat)]?.terminal?.window === window) }
    }

    private func openOnce(panel: String) async throws {
        window?.close()
        let window = try await WindowBench.window(of: scene.store, now: Snapshot.now, defaults: scene.preferences.defaults, appearance: .darkAqua,
                                                  size: Self.size, panel: panel, active: true)
        window.styleMask.insert(.fullSizeContentView)
        window.setContentSize(Self.size)
        self.window = window
        isNew = true
        try await Task.sleep(for: .milliseconds(1200))
    }

    /// La charla entera, de una vez.
    func write(_ chat: ShowcaseWorld.Chat, _ text: String) {
        guard let terminal = scene.store.runtimes[scene.id(chat)]?.terminal else { return }
        let size = terminal.terminalDimensions
        terminal.feed(text: "\u{1B}[?25l\u{1B}[2J\u{1B}[H" + text.replacingOccurrences(of: "\n", with: "\r\n"))
        if chat == .stock { terminal.feed(text: ShowcaseWorld.claudePrompt(rows: size.rows, columns: size.cols)) }
        // Fuera de la pantalla no hay quien refresque lo que se dibuja: acomodar el cursor lo hace.
        terminal.updateCursorPosition()
    }

    func settle() async throws { try await Task.sleep(for: .milliseconds(500)) }
    func wait(_ seconds: Double) { now += seconds }
    func say(_ spanish: String, _ english: String) { script.titles.append(.init(at: now, text: ShowcaseWorld.say(spanish, english))) }

    /// Dónde está el mouse, desde arriba a la izquierda, `after` segundos después.
    func point(_ x: Double, _ y: Double, after: Double = 0, click: Bool = false) {
        script.pointers.append(.init(at: now + after, x: x, y: y, clicks: click))
    }

    /// Acercarse a un punto, o volver a la ventana entera.
    func look(at point: CGPoint?, zoom: Double = 1) {
        let center = point ?? CGPoint(x: Self.size.width / 2, y: Self.size.height / 2)
        script.cameras.append(.init(at: now, x: center.x, y: center.y, zoom: zoom))
    }

    func shoot(for seconds: Double, fade: Bool = false) throws {
        let window = try #require(window), image = try WindowBench.image(of: window, terminals: true)
        try ShowcaseWorld.lightUp(window, in: image)
        let file = String(format: "%04d.jpg", script.shots.count)
        try image.representation(using: .jpeg, properties: [.compressionFactor: 0.95])?.write(to: folder.appendingPathComponent(file))
        script.shots.append(.init(at: now, file: file, fades: fade || isNew))
        isNew = false
        now += seconds
    }

    /// Escribe la charla de a poco, como sale de un agente: las frases por palabras y lo demás por renglón.
    func type(_ chat: ShowcaseWorld.Chat, _ text: String, from first: Int, pace: Double) async throws {
        let lines = text.components(separatedBy: "\n")
        func show(_ shown: [String], for seconds: Double) async throws {
            write(chat, shown.joined(separator: "\n"))
            await Task.yield()
            try shoot(for: seconds)
        }
        try await show(Array(lines.prefix(first)), for: 0.6)
        for index in lines.indices.dropFirst(first) where !lines[index].isEmpty {
            let before = Array(lines[..<index]), words = lines[index].components(separatedBy: " ")
            guard !lines[index].contains("\u{1B}"), words.count > 6 else { try await show(before + [lines[index]], for: pace); continue }
            for end in stride(from: 3, to: words.count, by: 3) { try await show(before + [words[..<end].joined(separator: " ")], for: 0.09) }
            try await show(before + [lines[index]], for: pace * 1.6)
        }
    }

    func finish() throws {
        window?.close()
        script.length = now
        script.ending = [ShowcaseWorld.say("Gratis y de código abierto", "Free and open source"), "havebee.com"]
        try JSONEncoder().encode(script).write(to: folder.appendingPathComponent("guion.json"))
    }
}

private extension ShowcaseWorld {
    static func say(_ spanish: Double, _ english: Double) -> Double { say("es", "en") == "es" ? spanish : english }
}
