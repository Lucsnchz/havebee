import AppKit
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// La vista compacta en una ventana, con el mouse sobre el riel.
@MainActor
final class RailBench: MouseBench {
    let daily: DailyWorld
    let rail = RailModel()
    let window: NSWindow
    let host: NSView
    private let preferences = SnapshotDefaults()

    init(_ daily: DailyWorld, height: CGFloat = 760) async throws {
        await SharedMouse.take()
        _ = NSApplication.shared
        self.daily = daily
        let size = CGSize(width: 900, height: height)
        host = NSHostingView(rootView: CompactLayout(rail: rail).environment(daily.store).environment(\.hiveNow, daily.world.now)
            .environment(\.floatingMaterial, .translucent)
            .defaultAppStorage(preferences.defaults).frame(width: size.width, height: size.height))
        window = ActiveWindow(contentRect: NSRect(origin: NSPoint(x: -9000, y: -9000), size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        #expect(await waitUntil { daily.store.visibleProjects.allSatisfy { self.rail.rows[.project($0.id)] != nil } && self.rail.rows[.home] != nil })
        try await settle()
    }

    deinit {
        MainActor.assumeIsolated {
            window.close()
            SharedMouse.release()
        }
    }

    /// Espera a que los íconos terminen de acomodarse.
    func settle() async throws {
        var before: [RailModel.Item: RailModel.Row]
        repeat {
            before = rail.rows
            try await pause()
        } while rail.rows != before
    }

    func item(_ name: String) -> RailModel.Item {
        name == "Inicio" ? .home : .project(daily.store.projects.first { $0.name == name }!.id)
    }

    /// Los proyectos del riel, en orden.
    var order: String {
        daily.store.visibleProjects.filter { !$0.project.isScratch }.sorted { rail.rows[.project($0.id)]!.frame.minY < rail.rows[.project($1.id)]!.frame.minY }
            .map(\.project.name).joined(separator: " ")
    }

    /// Un punto de la ventana, medido desde arriba.
    func at(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: host.bounds.height - y) }

    /// El medio de un ícono, o más arriba (`along` 0) o más abajo (1).
    func point(_ name: String, along: CGFloat = 0.5) throws -> NSPoint {
        let frame = try #require(rail.rows[item(name)]).frame
        return at(frame.midX, frame.minY + frame.height * along)
    }

    /// El puntero sale del riel.
    func leave() async throws {
        try await move(at(36, 300))
        try await move(at(500, 400))
    }
}
