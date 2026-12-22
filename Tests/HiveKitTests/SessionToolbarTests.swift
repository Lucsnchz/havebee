import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// Una ventana con la vista de una sesión y su barra de herramientas, para contar lo que hay en la barra.
@MainActor
private final class ToolbarWindow {
    let window: NSWindow
    let host: NSView
    private let suite = "hive-toolbar-tests-\(UUID().uuidString)"
    private let storage: UserDefaults

    init(_ view: some View, size: CGSize, dark: Bool) {
        _ = NSApplication.shared
        storage = UserDefaults(suiteName: suite)!
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
            .defaultAppStorage(storage))
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = appearance
        host.appearance = appearance
        host.layoutSubtreeIfNeeded()
    }

    var itemCount: Int {
        host.layoutSubtreeIfNeeded()
        return window.toolbar?.items.count ?? 0
    }

    /// Guarda la captura con la barra (con `HIVE_SNAPSHOTS`).
    func capture(_ name: String) -> NSBitmapImageRep? {
        let target: NSView = window.contentView?.superview ?? host
        target.layoutSubtreeIfNeeded()
        guard let rep = Snapshot.bitmap(for: target) else { return nil }
        target.cacheDisplay(in: target.bounds, to: rep)
        if let dir = ProcessInfo.processInfo.environment["HIVE_SNAPSHOTS"], let png = rep.representation(using: .png, properties: [:]) {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        return rep
    }

    func close() {
        window.close()
        storage.removePersistentDomain(forName: suite)
    }
}

@MainActor
@Suite("Barra de la sesión", .serialized)
struct SessionToolbarTests {
    /// Un repo con una sesión de Claude lanzada (con procesos falsos).
    private func storeWithClaude() async throws -> (TestWorld, GitRepo, AppStore, Session) {
        let world = TestWorld()
        let repo = GitRepo(name: "tienda")
        let store = world.makeStore()
        await store.addProject(at: repo.path)
        let project = try #require(store.repoProjects.first)
        store.requestNewSession(branchId: project.branches[0].id, kind: .claude)
        let session = try #require(store.project(project.id)?.branches[0].sessions.first)
        store.activate(session.id)
        #expect(await waitUntil { store.runtimes[session.id]?.terminal != nil })
        return (world, repo, store, session)
    }

    @Test("Sin sitio, sin remoto y sin uso no quedan cápsulas vacías; cuando aparecen, suman su botón")
    func noEmptyToolbarItems() async throws {
        let (world, repo, store, session) = try await storeWithClaude()
        defer { withExtendedLifetime((world, repo)) {} }
        let empty = UsageMonitor(interval: 3600)
        // Con lugar para todos: si no, pasan a «Acciones».
        let size = CGSize(width: 1700, height: 500)
        var base: [Bool: Int] = [:]
        for dark in [true, false] {
            let plain = ToolbarWindow(NavigationStack { SessionDetailView(sessionId: session.id, usage: empty) }.environment(store), size: size, dark: dark)
            defer { plain.close() }
            #expect(await waitUntil(timeout: 10) { plain.itemCount > 0 })
            // Le damos tiempo a la lectura del sitio y del remoto (no hay ninguno: no tienen que aparecer).
            try? await Task.sleep(nanoseconds: 800_000_000)
            base[dark] = plain.itemCount
            _ = plain.capture(dark ? "ts-sesion-sin-sitio-ni-remoto" : "ts-sesion-sin-sitio-ni-remoto-claro")
        }

        // Con remoto, sitio (polyscope.json) y uso del contexto aparecen tres botones más.
        repo.sh("git remote add origin git@gitlab.com:dizeg/tienda.git")
        repo.write("polyscope.json", #"{"preview": {"url": "https://{{folder}}.test"}}"#)
        // El uso lo lee el monitor del archivo que deja la barra de estado de Claude.
        try FileManager.default.createDirectory(at: world.paths.usageDir, withIntermediateDirectories: true)
        try #"{"context_window":{"used_percentage":84}}"#
            .write(to: world.paths.usageDir.appendingPathComponent("\(session.id.uuidString).json"), atomically: true, encoding: .utf8)
        let full = UsageMonitor(interval: 3600)
        for dark in [true, false] {
            let rich = ToolbarWindow(NavigationStack { SessionDetailView(sessionId: session.id, usage: full) }.environment(store), size: size, dark: dark)
            defer { rich.close() }
            let expected = (base[dark] ?? 0) + 3
            #expect(await waitUntil(timeout: 10) { rich.itemCount >= expected }, "\(rich.itemCount) en lugar de \(expected)")
            _ = rich.capture(dark ? "ts-sesion-con-sitio-y-remoto" : "ts-sesion-con-sitio-y-remoto-claro")
        }
    }

    @Test("Lo leído para otra carpeta no se muestra")
    func loadedIsKeyed() {
        let loaded = SessionLoaded(key: "/a", value: "https://a.test")
        #expect(loaded.value(for: "/a") == "https://a.test")
        #expect(loaded.value(for: "/b") == nil)
        #expect(SessionLoaded<String>(key: "/a", value: nil).value(for: "/a") == nil)
    }
}

/// La ventana entera con una sesión que tiene todo lo que puede ir en la barra: contexto, comandos, sitio y remoto.
@MainActor
private final class BarBench {
    let daily: DailyWorld
    let bench: WindowBench
    var window: NSWindow { bench.window }

    init(layout: HiveLayout, width: CGFloat = 1920, appearance: NSAppearance.Name = .darkAqua, beside: Bool = false) async throws {
        daily = try DailyWorld()
        let project = try #require(daily.store.project(daily.id("tienda")))
        _ = ProcessCommandRunner().run("/bin/sh", ["-c", "git init -q -b main && git remote add origin git@gitlab.com:equipo/tienda.git"], cwd: project.path)
        try #"{"preview": {"url": "https://{{folder}}.test"}}"#.write(toFile: project.path + "/polyscope.json", atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: daily.world.paths.usageDir, withIntermediateDirectories: true)
        try #"{"context_window":{"used_percentage":84}}"#
            .write(to: daily.world.paths.usageDir.appendingPathComponent("\(daily.id(DailyWorld.working).uuidString).json"), atomically: true, encoding: .utf8)
        if beside {
            daily.store.viewBeside(daily.id(DailyWorld.idle))
            daily.store.select(.session(daily.id(DailyWorld.working)))
        }
        bench = try await WindowBench(daily, layout: layout, appearance: appearance, size: CGSize(width: width, height: 400))
        // Como en la app también con el árbol: la barra lateral llega hasta arriba y le saca lugar a la barra.
        bench.window.styleMask.insert(.fullSizeContentView)
        bench.window.setContentSize(CGSize(width: width, height: 400))
        try await settle()
    }

    /// El sitio y el remoto se leen aparte, y la barra se acomoda después.
    func settle() async throws { try await bench.pause(700) }

    func resize(_ width: CGFloat) async throws {
        window.setContentSize(CGSize(width: width, height: 400))
        try await bench.pause(250)
    }

    var items: [NSToolbarItem] { window.toolbar?.items ?? [] }
    /// Los que macOS mandó a »: tiene que ser siempre nada. Los espacios no cuentan.
    var hidden: [NSToolbarItem] {
        let visible = Set((window.toolbar?.visibleItems ?? []).map(ObjectIdentifier.init))
        return items.filter { !visible.contains(ObjectIdentifier($0)) && ($0.view != nil || $0 is NSToolbarItemGroup) }
    }

    /// Cuánto mide lo más ancho que no es un botón: el estado o, con dos a la vista, cuál es. El porcentaje de contexto
    /// y el aire entre los grupos miden menos de 60.
    var widestText: CGFloat { items.filter { $0.label.isEmpty }.compactMap(\.view?.frame.width).max() ?? 0 }

    /// Dónde empieza cada botón con nombre.
    var places: [String: CGFloat] {
        Dictionary(uniqueKeysWithValues: items.filter { !$0.label.isEmpty }.compactMap { item in
            item.view.map { (item.label.trimmingCharacters(in: .whitespaces), $0.convert($0.bounds, to: nil).minX.rounded()) }
        })
    }

    /// Los nombres de los botones, de izquierda a derecha. Los dos paneles van juntos en un grupo. Sin el que
    /// esconde la barra lateral, que es del sistema.
    var names: [String] {
        items.filter { !$0.itemIdentifier.rawValue.hasPrefix("com.apple") }.flatMap { item -> [String] in
            if let group = item as? NSToolbarItemGroup { return group.subitems.map(\.label) }
            return item.label.isEmpty ? [] : [item.label.trimmingCharacters(in: .whitespaces)]
        }
    }
}

@MainActor
@Suite("Barra de la sesión: nombres", .serialized)
struct SessionBarViewTests {
    nonisolated static let layouts = [HiveLayout.compact, .tree]

    @Test("Cada botón con su nombre y una sola vez: el + de las pestañas y el estado no se repiten en la vista compacta")
    func names() async throws {
        let compact = try await BarBench(layout: .compact)
        #expect(compact.names == ["Buscar", "Claude", "Historial", "Cambios", "Comandos", "Abrir sitio", "GitLab", "Acciones"])
        #expect(compact.widestText < 60)
        let tree = try await BarBench(layout: .tree)
        #expect(tree.names == ["Buscar", "Claude", "Historial", "Cambios", "Nueva sesión", "Comandos", "Abrir sitio", "GitLab", "Acciones"])
        // Además, el estado, que se pone al día solo: «Necesita permiso» es más largo que «Trabajando…».
        let working = tree.widestText
        #expect(working > 80)
        tree.daily.set(DailyWorld.working, .attention)
        #expect(await waitUntil { tree.widestText > working + 10 })
    }

    @Test("Con cualquier ancho macOS no esconde ninguno, ni corta un nombre: los que no entran pasan de a uno a «Acciones»",
          arguments: layouts, [false, true])
    func everyWidth(layout: HiveLayout, beside: Bool) async throws {
        let bar = try await BarBench(layout: layout, beside: beside)
        // El estado más largo.
        bar.daily.set(DailyWorld.working, .attention)
        var before = bar.names
        for width in [1920, 1760, 1600, 1440, 1280, 1160, 1080, 1000, 960, 920, 880] as [CGFloat] {
            try await bar.resize(width)
            let names = bar.names, squeezed = bar.items.filter { ($0.view?.frame.width ?? 0) < ($0.view?.fittingSize.width ?? 0) - 0.5 }
            #expect(bar.hidden.isEmpty && squeezed.isEmpty, "\(width): \(bar.hidden.map(\.label)) \(squeezed.map(\.label))")
            #expect(names.contains("Buscar") && names.last == "Acciones" && names.allSatisfy(before.contains), "\(width): \(names)")
            before = names
        }
        if !beside { #expect(before.contains("Historial") == (layout == .compact)) }
    }

    @Test("En el árbol, los botones no cambian ni se corren cuando el agente cambia de estado")
    func everyStatus() async throws {
        let bar = try await BarBench(layout: .tree)
        let runtime = try #require(bar.daily.store.runtimes[bar.daily.id(DailyWorld.working)])
        // Con un subagente todavía trabajando dice «En segundo plano…», el más largo.
        let statuses: [(SessionStatus, background: Int)] = [
            (.idle, 0), (.working, 0), (.working, 1), (.waiting, 0), (.attention, 0), (.failed, 0), (.paused, 0), (.stopping(restarting: true), 0),
            (.crashed(nil), 0), (.exited(255), 0),
        ]
        for width in [1520, 1400, 1280, 1240, 1176] as [CGFloat] {
            var before: (names: [String], places: [String: CGFloat])?
            for (status, background) in statuses {
                runtime.status = status
                runtime.backgroundAgents = background
                try await bar.resize(width)
                let now = (bar.names, bar.places)
                #expect(bar.hidden.isEmpty && now == before ?? now, "\(width) \(status)")
                before = now
            }
        }
    }

    @Test("Mientras publicás la rama, el aviso y su ✕ no pasan a «Acciones»")
    func busyRemote() async throws {
        let bar = try await BarBench(layout: .compact, width: 880)
        #expect(!bar.names.contains("GitLab") && bar.names.contains("Comandos"))
        let project = try #require(bar.daily.store.project(bar.daily.id("tienda")))
        let gate = DispatchSemaphore(value: 0)
        let task = bar.daily.store.runRemoteOperation(
            branchId: project.branches[0].id, directory: project.path, branchName: "main", label: "Publicando…", failureTitle: "", cancelledNotice: "",
            { _, _, _ in gate.wait(); return CommandResult(status: 0, stdout: "", stderr: "") })
        #expect(await waitUntil { bar.names.contains("GitLab") })
        try await bar.settle()
        #expect(bar.hidden.isEmpty)
        gate.signal()
        await task?.value
        #expect(await waitUntil { !bar.names.contains("GitLab") })
    }

    @Test("Con dos a la vista, la barra dice de cuál habla, y cambia con la que elegís", arguments: layouts)
    func whichPane(layout: HiveLayout) async throws {
        let bar = try await BarBench(layout: layout, beside: true)
        #expect(bar.names.contains("Claude") && !bar.names.contains("Codex"))
        #expect(bar.window.title == DailyWorld.working && bar.window.subtitle == "Panel izquierdo · tienda › main")
        // En la compacta el título de la ventana no se ve: el nombre va en la barra, entero si hay lugar.
        #expect((bar.widestText > BarMetrics.text(DailyWorld.working) + 20) == (layout == .compact))
        bar.daily.store.focusPane(.right)
        #expect(await waitUntil { bar.names.contains("Codex") && !bar.names.contains("Claude") })
        #expect(bar.window.title == DailyWorld.idle && bar.window.subtitle == "Panel derecho · tienda › main")
    }

    @Test("En el Resumen y en una rama, los botones también van con su nombre", arguments: layouts)
    func otherPages(layout: HiveLayout) async throws {
        let bar = try await BarBench(layout: layout), tree = layout == .tree
        let project = try #require(bar.daily.store.project(bar.daily.id("tienda")))
        let first = ["Buscar", tree ? "Vista compacta" : "Vista de árbol"]
        for (page, buttons) in [(SidebarItem.project(project.id), ["Nueva rama", "Personalizar", "Abrir en…"]),
                                (.branch(project.branches[0].id), (tree ? ["Nueva sesión"] : []) + ["Abrir en…"])] {
            bar.daily.store.select(page)
            #expect(await waitUntil { bar.names == first + buttons }, "\(bar.names)")
            try await bar.settle()
            // Con lugar para el ícono y el nombre entero.
            let named = bar.items.filter { (first + buttons).contains($0.label) }
            #expect(named.allSatisfy { ($0.view?.frame.width ?? 0) > BarMetrics.text($0.label) + 20 } && bar.hidden.isEmpty)
        }
    }

    @Test("«Acciones» tiene lo que salió de la barra, con sus atajos")
    @available(macOS 14.4, *)
    func more() async throws {
        let daily = try DailyWorld()
        daily.store.launch(daily.id(DailyWorld.working))
        let project = try #require(daily.store.project(daily.id("tienda"))), session = project.branches[0].sessions[0]
        let runtime = try #require(daily.store.runtimes[session.id])
        let remote = RemoteInfo(remote: RemoteHost.parse("git@gitlab.com:equipo/tienda.git"), defaultBase: "main")
        func menu(_ layout: HiveLayout, folded: Set<SessionBar.Item>) -> [NSMenuItem] {
            let defaults = SnapshotDefaults()
            defaults.defaults.set(layout.rawValue, forKey: "layout")
            let menu = NSHostingMenu(rootView: SessionMoreItems(
                project: project, branch: project.branches[0], session: session, runtime: runtime, site: "https://tienda.test", remote: remote,
                status: "Trabajando…", context: 84, folded: folded, sidePanel: .constant("history")).environment(daily.store).defaultAppStorage(defaults.defaults))
            menu.update()
            return menu.items
        }
        func shortcuts(_ items: [NSMenuItem]) -> [String: String] {
            Dictionary(items.filter { !$0.keyEquivalent.isEmpty }.map {
                ($0.title, ($0.keyEquivalentModifierMask.contains(.option) ? "⌥" : "") + "⌘" + $0.keyEquivalent.uppercased())
            }, uniquingKeysWith: { first, _ in first })
        }
        let always = ["Reiniciar (retoma la conversación)": "⌘R", "Buscar en la terminal…": "⌘F", "Detener": "⌘.", "Archivar": "⌘W"]
        let tree = menu(.tree, folded: [])
        #expect(shortcuts(tree) == always && tree.contains { $0.title == "Cambiar a la vista compacta" })
        let compact = menu(.compact, folded: [])
        #expect(shortcuts(compact) == always.merging(["Nueva sesión de Claude": "⌘T"]) { $1 })
        #expect(compact.contains { $0.title == "Cambiar a la vista de árbol" })
        // Los que no entraron, primero y en el orden de la barra.
        let all = menu(.tree, folded: Set(SessionBar.Item.allCases))
        #expect(all.prefix(9).map(\.title) == ["Trabajando…", UsageBadge.helpText(84), "Historial", "Cambios", "Nueva sesión de…", "Comandos", "Abrir sitio",
                                               "Copiar la URL del sitio", "GitLab"])
        #expect(shortcuts(all) == always.merging(["Nueva sesión de Claude": "⌘T", "Historial": "⌥⌘1", "Cambios": "⌥⌘2"]) { $1 })
        #expect(all[2].state == .on && all[3].state == .off)
    }

    @Test("Capturas a 1280 y 1920, en claro y en oscuro")
    func pictures() async throws {
        guard ProcessInfo.processInfo.environment["HIVE_SNAPSHOTS"] != nil else { return }
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, ""), (.aqua, "-claro")] {
            for width in [CGFloat(1280), 1920] {
                for layout in Self.layouts {
                    try await BarBench(layout: layout, width: width, appearance: appearance)
                        .bench.snapshot("barra-\(layout == .tree ? "arbol" : "compacta")-\(Int(width))\(suffix)")
                }
                try await BarBench(layout: .compact, width: width, appearance: appearance, beside: true).bench.snapshot("barra-dos-\(Int(width))\(suffix)")
            }
        }
    }
}
