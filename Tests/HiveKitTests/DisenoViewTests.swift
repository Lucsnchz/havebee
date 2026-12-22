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
            try await WindowBench(daily, appearance: appearance).picture("diseno-01-sesion\(suffix)")
            try await WindowBench(daily, appearance: appearance, panel: "history").picture("diseno-02-historial\(suffix)")
            try await WindowBench(daily, layout: .tree, appearance: appearance).picture("diseno-03-arbol\(suffix)")
            daily.store.select(.project(daily.id("tienda")))
            try await WindowBench(daily, appearance: appearance).picture("diseno-04-resumen\(suffix)")
            daily.store.select(nil)
            try await WindowBench(daily, appearance: appearance).picture("diseno-05-inicio\(suffix)")
        }
    }
}
