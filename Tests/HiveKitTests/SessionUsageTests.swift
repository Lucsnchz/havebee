import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
@Suite("Modelo, esfuerzo, contexto y líneas de cada sesión", .serialized)
struct SessionUsageTests {
    private let stock = "Agregá validación de stock"
    private let payments = "Revisá los tests de pagos"
    private let hero = "Cambiá el hero"
    private let api = "Migrá la API de pagos a la v2"
    private let closed = "Geocodificar direcciones viejas de clientes"

    /// Lo que dejarían Claude y Codex en el disco, leído como lo lee la app.
    private func usage(_ w: HomeWorld) async throws -> UsageMonitor {
        try FileManager.default.createDirectory(at: w.world.paths.usageDir, withIntermediateDirectories: true)
        let (soon, later) = (Int(Snapshot.now.timeIntervalSince1970) + 7200, Int(Snapshot.now.timeIntervalSince1970) + 3 * 86_400)
        func claude(_ name: String, _ context: Int, _ model: String, _ effort: String?, _ added: Int, _ removed: Int) throws {
            let json = """
            {"model":{"id":"x","display_name":"\(model)"},\(effort.map { "\"effort\":{\"level\":\"\($0)\"}," } ?? "")
             "cost":{"total_cost_usd":9.87,"total_lines_added":\(added),"total_lines_removed":\(removed)},"context_window":{"used_percentage":\(context)},
             "rate_limits":{"five_hour":{"used_percentage":23,"resets_at":\(soon)},"seven_day":{"used_percentage":41,"resets_at":\(later)}}}
            """
            try json.write(to: w.world.paths.usageDir.appendingPathComponent("\(w.id(name).uuidString).json"), atomically: true, encoding: .utf8)
        }
        try claude("Notificaciones push", 12, "Haiku 5", nil, 0, 0)
        try claude("Reporte de ventas", 97, "Opus 5.6 (1M context)", "xhigh", 1840, 1207)
        try claude(stock, 62, "Sonnet 5.6", "medium", 120, 30)
        try claude(api, 84, "Opus 5.6", "high", 310, 95)
        // De la última vez que se abrió.
        try claude(closed, 50, "Opus 5.6", "high", 9, 9)
        let thread = try #require(w.store.sessionContext(w.id(payments))?.session.agentSessionId)
        w.world.dir.write("codex/sessions/2026/10/14/rollout-2026-10-14T10-00-00-\(thread).jsonl", """
        {"timestamp":"2026-10-14T10:00:00Z","type":"session_meta","payload":{"id":"\(thread)","cwd":"/x","source":"cli"}}
        {"timestamp":"2026-10-14T10:05:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":51680},"model_context_window":258400},"rate_limits":{"primary":{"used_percent":80.0,"window_minutes":10080,"resets_at":\(later)},"secondary":null}}}
        """)
        let monitor = UsageMonitor(interval: 3600)
        monitor.attach(w.store)
        #expect(await waitUntil { monitor.sessions.count == 6 })
        return monitor
    }

    @Test("Solo de las abiertas, y solo lo que informaron")
    func text() async throws {
        let w = try HomeWorld.busy()
        let monitor = try await usage(w)
        func text(_ name: String) throws -> String? {
            let ctx = try #require(w.store.sessionContext(w.id(name)))
            return monitor.text(for: ctx.session, runtime: w.store.runtimes[ctx.session.id])?.spoken
        }
        #expect(try text(stock) == "Sonnet 5.6, esfuerzo medio, 62 % del contexto ocupado, 120 líneas agregadas y 30 sacadas")
        #expect(try text(payments) == "20 % del contexto ocupado")
        #expect(try text(hero) == nil)
        #expect(try text(closed) == nil)
        // Pasó a otra IA: lo que informó la anterior ya no vale.
        let other = try #require(w.store.sessionContext(w.id(payments))).session
        var changed = other
        changed.kind = .claude
        #expect(monitor.text(for: changed, runtime: w.store.runtimes[other.id]) == nil)
    }

    @Test("Lo que Claude informó antes de abrirla ahora no se muestra; lo de Codex, que es de la conversación que retoma, sí")
    func beforeLaunch() async throws {
        let w = try HomeWorld.busy()
        let monitor = try await usage(w)
        let file = w.world.paths.usageDir.appendingPathComponent("\(w.id(stock).uuidString).json")
        let launched = Date()
        for name in [stock, payments] { w.store.projects.updateSession(w.id(name)) { $0.lastLaunchedAt = launched } }
        func text(_ name: String) throws -> String? {
            let ctx = try #require(w.store.sessionContext(w.id(name)))
            return monitor.text(for: ctx.session, runtime: w.store.runtimes[ctx.session.id])?.spoken
        }
        func report(at date: Date) async throws {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            monitor.refresh()
            #expect(await waitUntil { abs((monitor.sessions[w.id(stock)]?.updatedAt ?? .distantPast).timeIntervalSince(date)) < 1 })
        }
        try await report(at: launched.addingTimeInterval(-9 * 86_400))
        #expect(try text(stock) == nil)
        #expect(try text(payments) == "20 % del contexto ocupado")
        // Tampoco ocupa el primer lugar de la lista con un contexto que no es el de ahora.
        let open = AgentUsagePopover.openSessions(w.store, monitor: monitor)
        #expect(open.first { $0.item.session.name == stock }?.usage == nil)
        // Apenas informa en esta ejecución, vuelve.
        try await report(at: launched.addingTimeInterval(5))
        #expect(try text(stock)?.hasPrefix("Sonnet 5.6") == true)
    }

    @Test("«IAs y uso» lista las abiertas: primero las de contexto más lleno, después las que no lo informan")
    func openSessions() async throws {
        let w = try HomeWorld.busy()
        let open = AgentUsagePopover.openSessions(w.store, monitor: try await usage(w))
        #expect(open.map(\.item.session.name) == ["Reporte de ventas", api, stock, payments, "Notificaciones push", hero, "Exportar PDF", "Plantillas"])
        #expect(open.map { $0.usage != nil } == [true, true, true, true, true, false, false, false])
    }

    @Test("Tocar una de la lista abre esa sesión")
    func opens() async throws {
        let w = try HomeWorld.busy()
        let bench = try await HomeBench(w, size: CGSize(width: 700, height: 540),
                                        content: AnyView(AgentUsagePopover(monitor: try await usage(w), now: { Snapshot.now })))
        // La segunda, a la derecha de las cuentas.
        try await bench.click(500, 135)
        #expect(await waitUntil { w.store.selection == .session(w.id(api)) })
    }

    @Test("Las tarjetas y el panel, en claro y oscuro")
    func snapshots() async throws {
        let w = try HomeWorld.busy()
        let monitor = try await usage(w)
        for (width, height, name) in [(CGFloat(1848), CGFloat(1000), "inicio-datos-1920"), (1028, 1000, "inicio-datos-1100"), (640, 1500, "inicio-datos-angosto")] {
            let reps = await Snapshot.render(EmptyDetailView(monitor: monitor).environment(w.store), size: CGSize(width: width, height: height), name: name,
                                             defaults: SnapshotDefaults().defaults)
            for rep in reps { #expect(Snapshot.distinctColors(rep) > 3) }
        }
        let panel = await Snapshot.render(AgentUsagePopover(monitor: monitor, now: { Snapshot.now }).environment(w.store),
                                          size: CGSize(width: 720, height: 640), name: "ias-y-uso", defaults: SnapshotDefaults().defaults)
        for rep in panel { #expect(Snapshot.distinctColors(rep) > 3) }
        // Sin nada abierto, solo las cuentas.
        let idle = try HomeWorld([HomeWorld.Entry(project: "tienda", session: stock)])
        let alone = await Snapshot.render(AgentUsagePopover(monitor: UsageMonitor(interval: 3600), now: { Snapshot.now }).environment(idle.store),
                                          size: CGSize(width: 370, height: 480), name: "ias-y-uso-sin-sesiones", defaults: SnapshotDefaults().defaults)
        for rep in alone { #expect(Snapshot.distinctColors(rep) > 3) }
    }
}
