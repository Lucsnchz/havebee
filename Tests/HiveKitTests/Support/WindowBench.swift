import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// Proyectos como los de todos los días, sin git: dos fijados, uno abierto con dos ramas y cinco sesiones en
/// distintos estados, y otros con algo trabajando o esperando. Para ver la ventana entera.
@MainActor
final class DailyWorld {
    let world = TestWorld()
    let store: AppStore
    private let folders = TempDir("hive-ventana")
    private let ids: [String: UUID]

    static let working = "Agregar validación de stock al checkout"
    static let idle = "Revisar los tests de pagos que fallan en CI"
    static let pending = "Cupones con vencimiento y tope de uso por cliente"
    static let attention = "Migrar los pagos"

    init() throws {
        let folders = self.folders, now = world.now, lastWeek = world.now.addingTimeInterval(-7 * 86_400)
        func session(_ name: String, _ kind: SessionKind = .claude, at date: Date? = nil) -> Session {
            Session(name: name, kind: kind, createdAt: date ?? now, autoNamed: false)
        }
        func project(_ name: String, _ color: TintColor, _ sessions: [Session], pinned: Bool = false, extra: [Branch] = []) -> Project {
            Project(name: name, path: folders.subdir(name).path, branches: [Branch(name: "main", mode: .main, sessions: sessions)] + extra,
                    color: color, icon: .initials, pinned: pinned)
        }
        let coupons = Branch(name: "feature/cupones", mode: .worktree, worktreePath: folders.subdir("tienda-cupones").path,
                             sessions: [session(Self.pending), session("Traducir los mails", .grok)])
        let projects = [
            project("pagos", .purple, [session(Self.attention, .codex)], pinned: true),
            project("plagas", .teal, [session("Plantillas de WhatsApp")], pinned: true),
            project("tienda", .amber, [session(Self.working), session(Self.idle, .codex), session("Terminal 1", .shell)], extra: [coupons]),
            project("bevo", .blue, [session("Etiquetas térmicas")]),
            project("landing", .pink, [session("Textos de la portada")]),
            project("facturador", .orange, [session("Notas de crédito", at: lastWeek)]),
        ]
        var ids: [String: UUID] = [:]
        for project in projects {
            ids[project.name] = project.id
            for session in project.allSessions { ids[session.name] = session.id }
        }
        self.ids = ids
        try StateStore(file: world.paths.stateFile).save(HiveState(
            projects: projects, mainHeads: Dictionary(uniqueKeysWithValues: projects.map { ($0.id, "main") })))
        store = world.makeStore()
        for project in projects { for session in project.allSessions { store.activate(session.id) } }
        set(Self.working, .working)
        set(Self.idle, .idle)
        set(Self.pending, .waiting, unseen: true)
        set("Traducir los mails", .idle)
        set(Self.attention, .attention, unseen: true)
        set("Plantillas de WhatsApp", .idle)
        set("Etiquetas térmicas", .working)
        set("Textos de la portada", .waiting, unseen: true)
        set("Notas de crédito", .idle)
        open(Self.working)
    }

    /// Una sesión o un proyecto, por su nombre.
    func id(_ name: String) -> UUID { ids[name]! }

    func set(_ name: String, _ status: SessionStatus, unseen: Bool = false) {
        store.runtimes[id(name)]?.status = status
        store.runtimes[id(name)]?.unseen = unseen
    }

    func open(_ session: String) { store.select(.session(id(session))) }
}

/// La ventana de Havebee entera, con su barra de herramientas, fuera de la pantalla.
@MainActor
final class WindowBench: MouseBench {
    let daily: DailyWorld
    let window: NSWindow
    let preferences = SnapshotDefaults()
    var defaults: UserDefaults { preferences.defaults }
    var host: NSView { window.contentView! }

    init(_ daily: DailyWorld, layout: HiveLayout = .compact, appearance: NSAppearance.Name = .darkAqua,
         size: CGSize = CGSize(width: 1920, height: 1000), panel: String = "", theme: TerminalPreferences.Theme = .system,
         material: FloatingMaterial = .translucent, active: Bool = false, stats: UsageStats = .shared) async throws {
        _ = NSApplication.shared
        self.daily = daily
        preferences.defaults.set(layout.rawValue, forKey: "layout")
        preferences.defaults.set(panel, forKey: "sessionSidePanel")
        preferences.defaults.set(theme.rawValue, forKey: TerminalPreferences.themeKey)
        // Cada terminal lee sus ajustes por su cuenta: sin esto quedaba con el tema de la app.
        for terminal in daily.store.runtimes.values.compactMap(\.terminal) { TerminalTheme.apply(to: terminal, defaults: preferences.defaults) }
        let view = ContentView(stats: stats).environment(daily.store).environment(\.hiveNow, daily.world.now)
            .environment(\.floatingMaterial, material).defaultAppStorage(preferences.defaults)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Como la que arma SwiftUI, el contenido sigue debajo de la barra (con el árbol, así no se dibuja la lista).
        let style: NSWindow.StyleMask = [.titled, .closable, .resizable, .miniaturizable]
        // `active`: como la que estás usando. En las demás, macOS se guarda el primer clic.
        window = (active ? ActiveWindow.self : NSWindow.self).init(
            contentRect: NSRect(origin: NSPoint(x: -9000, y: -9000), size: size),
            styleMask: layout == .compact ? style.union(.fullSizeContentView) : style, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = NSHostingView(rootView: view)
        window.setContentSize(size)
        window.toolbarStyle = layout == .compact ? .unifiedCompact : .unified
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(900))
        window.titleVisibility = layout == .compact ? .hidden : .visible
        try await Task.sleep(for: .milliseconds(200))
    }

    deinit { MainActor.assumeIsolated { window.close() } }

    /// La ventana como imagen. La terminal se esconde: `cacheDisplay` la pinta de blanco.
    func image() throws -> NSBitmapImageRep {
        let frame = try #require(window.contentView?.superview)
        let terminals = Self.terminals(in: frame)
        terminals.forEach { $0.isHidden = true }
        defer { terminals.forEach { $0.isHidden = false } }
        frame.layoutSubtreeIfNeeded()
        let rep = try #require(Snapshot.bitmap(for: frame))
        frame.cacheDisplay(in: frame.bounds, to: rep)
        return rep
    }

    /// El color en un punto de la ventana, desde arriba a la izquierda.
    static func color(_ rep: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> NSColor {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        return rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) ?? .clear
    }

    /// Con HIVE_SNAPSHOTS guarda la imagen.
    @discardableResult
    func snapshot(_ name: String) throws -> NSBitmapImageRep {
        let rep = try image()
        if let folder = ProcessInfo.processInfo.environment["HIVE_SNAPSHOTS"] {
            try rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
        return rep
    }

    private static func terminals(in view: NSView) -> [NSView] {
        view is HiveTerminalView ? [view] : view.subviews.flatMap(terminals)
    }
}
