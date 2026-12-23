import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// El hook de verdad, como lo corre Claude, con un pedido inventado. No corre ningún agente.
@MainActor
final class PermissionHook {
    /// Lo que le contestó a Claude («» si nada), o nil si todavía espera.
    private(set) var output: String?
    private let process = Process()
    private let pipe = Pipe()

    init(_ w: HomeWorld, _ session: String, _ payload: JSONValue, launch: UUID? = nil) throws {
        let paths = w.world.paths
        let input = w.world.dir.write("pedido-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: payload.anyValue).write(to: input)
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "\"$HIVE_PERMISSION_BIN\" < \(shellQuote(input.path))"]
        process.environment = ["HIVE_PERMISSION_BIN": paths.permissionBin.path, "HIVE_PERMISSION_DIR": paths.permissionsDir.path,
                               "HIVE_SESSION_ID": w.id(session).uuidString, "HIVE_LAUNCH_ID": (launch ?? w.runtime(session).launchId).uuidString]
        process.standardOutput = pipe
        process.terminationHandler = { [weak self, pipe] _ in
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Task { @MainActor in self?.output = text }
        }
        try process.run()
    }

    /// Claude corta el hook cuando ya no lo necesita.
    func kill() { process.terminate() }

    var decision: String? { output.flatMap { JSONValue.parse($0) }?["hookSpecificOutput"]?["decision"]?["behavior"]?.string }
}

extension HomeBench {
    /// Los cuadros que se desplazan, con el del Inicio.
    var scrolls: [NSScrollView] {
        func find(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(find) }
        return find(host)
    }
}

extension HomeWorld {
    static func payload(_ command: String, _ extra: [String: JSONValue] = [:]) -> JSONValue {
        .object(["hook_event_name": "PermissionRequest", "tool_name": "Bash", "permission_mode": "default",
                 "tool_input": ["command": .string(command), "description": "Corre las migraciones"]].merging(extra) { $1 })
    }

    /// Prende el ajuste, con los scripts instalados.
    func answersPermissions() throws {
        try EventBridge.install(paths: world.paths)
        world.settings.answersPermissions = true
        store.syncPermissionDesk()
        #expect(store.permissionDesk != nil)
    }

    /// Un aviso de Claude, como lo deja su hook.
    func send(_ session: String, _ name: String, _ payload: JSONValue) {
        store.handle([HiveEvent(sessionId: id(session), source: "claude", name: name, payload: payload)])
    }

    /// Claude pide un permiso: llega el aviso de siempre y el hook se queda esperando.
    func ask(_ session: String, _ payload: JSONValue) async throws -> PermissionHook {
        let before = runtime(session).permissionOffers.count
        let hook = try PermissionHook(self, session, payload)
        send(session, "PermissionRequest", payload)
        #expect(await waitUntil { runtime(session).permissionOffers.count == before + 1 })
        return hook
    }
}

@MainActor
@Suite("Permisos desde el Inicio: qué se contesta y qué no", .serialized)
struct PermissionAnswerTests {
    private let push = "Notificaciones push"
    private let stock = "Agregá validación de stock"

    private func world() throws -> HomeWorld {
        let w = try HomeWorld.busy()
        w.set(push, .working)
        try w.answersPermissions()
        return w
    }

    @Test("Viene apagado: no se escucha nada, no se crea la carpeta y Claude arranca como siempre")
    func offByDefault() throws {
        #expect(!AppSettings().answersPermissions && !AppSettings.read(UserDefaults(suiteName: "nada-\(UUID())")!).answersPermissions)
        let w = try HomeWorld.busy()
        w.store.syncPermissionDesk()
        w.store.tick()
        #expect(w.store.permissionDesk == nil && !FileManager.default.fileExists(atPath: w.world.paths.permissionsDir.path))
        func launch() throws -> LaunchContext {
            let ctx = try #require(w.store.sessionContext(w.id(push)))
            return w.store.launchContextBuilder(for: ctx.session, project: ctx.project, branch: ctx.branch, directory: "/x").build()
        }
        #expect(try !launch().answersPermissions)
        w.world.settings.answersPermissions = true
        #expect(try launch().answersPermissions)
    }

    @Test("Permitir y rechazar le llegan a Claude, la sesión vuelve a trabajar y deja de estar sin ver", arguments: [true, false])
    func answer(allow: Bool) async throws {
        let w = try world()
        let hook = try await w.ask(push, HomeWorld.payload("php artisan migrate --force"))
        let rt = w.runtime(push), offer = try #require(rt.permissionOffer)
        #expect(rt.status == .attention && rt.unseen)
        #expect(offer.details.parts.first?.text == "php artisan migrate --force")
        w.store.answerPermission(offer.id, of: w.id(push), allow: allow)
        #expect(await waitUntil { hook.output != nil })
        #expect(hook.decision == (allow ? "allow" : "deny"))
        #expect(await waitUntil { rt.status == .working })
        #expect(!rt.unseen && rt.permissionOffers.isEmpty && w.store.undoAction == nil)
    }

    @Test("Contestado en la terminal: el botón ya no hace nada y lo dice, y el hook termina sin decir nada", arguments: ["\r", "\u{1B}", "2"])
    func answeredInTerminal(key: String) async throws {
        let w = try world()
        let hook = try await w.ask(push, HomeWorld.payload("rm -rf storage"))
        let offer = try #require(w.runtime(push).permissionOffer)
        w.store.userInput(w.id(push), Array(key.utf8)[...])
        #expect(w.runtime(push).permissionOffers.isEmpty)
        w.store.answerPermission(offer.id, of: w.id(push), allow: true)
        #expect(w.store.undoAction?.message == "Ese pedido ya no espera una respuesta: no se mandó nada.")
        #expect(await waitUntil { hook.output != nil })
        #expect(hook.output == "")
    }

    @Test("Si abrís la sesión o ya la estabas mirando, se contesta en la terminal; el hook no la hace esperar")
    func seenInTerminal() async throws {
        let w = try world()
        let hook = try await w.ask(push, HomeWorld.payload("rm -rf storage"))
        w.store.select(.session(w.id(push)))
        w.store.activate(w.id(push))
        #expect(w.runtime(push).permissionOffers.isEmpty && w.runtime(push).permissionNote?.reason == .seen)
        #expect(await waitUntil { hook.output == "" })
        // El siguiente llega con la sesión delante.
        w.world.appActive = true
        let next = try PermissionHook(w, push, HomeWorld.payload("ls"))
        #expect(await waitUntil { next.output == "" })
        #expect(w.runtime(push).permissionOffers.isEmpty)
        // Si la app no está adelante, no la estás mirando. Al volver, sí.
        w.world.appActive = false
        let away = try await w.ask(push, HomeWorld.payload("ls -a"))
        #expect(away.output == nil)
        w.store.appBecameActive()
        #expect(await waitUntil { away.output == "" })
    }

    @Test("Con dos sesiones a la vista, la de al lado también se contesta en la terminal")
    func seenBeside() async throws {
        let w = try world()
        w.set(stock, .working)
        w.store.select(.session(w.id("Revisá los tests de pagos")))
        w.store.viewBeside(w.id(stock))
        #expect(w.store.shownSessions.last == w.id(stock))
        let away = try await w.ask(stock, HomeWorld.payload("ls -a"))
        w.world.appActive = true
        w.store.appBecameActive()
        #expect(await waitUntil { away.output == "" })
        #expect(w.runtime(stock).permissionOffers.isEmpty && w.runtime(stock).permissionNote?.reason == .seen)
        let next = try PermissionHook(w, stock, HomeWorld.payload("ls"))
        #expect(await waitUntil { next.output == "" })
        #expect(w.runtime(stock).permissionOffers.isEmpty)
    }

    @Test("Vencido, cortado por Claude, resuelto solo o de otro arranque: no queda nada para contestar")
    func stale() async throws {
        let w = try world()
        let rt = w.runtime(push)
        var hook = try await w.ask(push, HomeWorld.payload("uno"))
        var offer = try #require(rt.permissionOffer)
        w.world.advance(TimeInterval(PermissionBridge.answerTimeout))
        w.store.answerPermission(offer.id, of: w.id(push), allow: true)
        #expect(rt.permissionOffer?.answer == nil)
        w.store.tick()
        #expect(rt.permissionOffers.isEmpty && rt.permissionNote?.reason == .expired)
        #expect(await waitUntil { hook.output == "" })

        // Claude mató al hook: lo contestaron en otro lado.
        _ = try await w.ask(push, HomeWorld.payload("dos"))
        offer = try #require(rt.permissionOffer)
        let killed = try await w.ask(push, HomeWorld.payload("tres"))
        killed.kill()
        #expect(await waitUntil { rt.permissionOffers.map(\.id) == [offer.id] })
        #expect(rt.permissionNote?.reason == .gone)

        // La herramienta corrió, o la tanda se resolvió.
        w.store.handle([HiveEvent(sessionId: w.id(push), source: "claude", name: "PostToolUse", payload: HomeWorld.payload("dos"))])
        #expect(rt.permissionOffers.isEmpty)
        hook = try await w.ask(push, HomeWorld.payload("cuatro"))
        w.store.handle([HiveEvent(sessionId: w.id(push), source: "claude", name: "PostToolBatch",
                                  payload: ["tool_calls": [HomeWorld.payload("cuatro")]])])
        #expect(rt.permissionOffers.isEmpty)
        #expect(await waitUntil { hook.output == "" })

        // De antes de reiniciarla, de otra sesión o de una que no está.
        let old = try PermissionHook(w, push, HomeWorld.payload("cinco"), launch: UUID())
        #expect(await waitUntil { old.output == "" })
        let closed = try PermissionHook(w, "Claude 1", HomeWorld.payload("seis"))
        #expect(await waitUntil { closed.output == "" })
        #expect(w.store.runtimes.values.allSatisfy { $0.permissionOffers.isEmpty })
    }

    @Test("Las preguntas y los planes no se contestan desde ahí, y lo que no se puede leer entero tampoco")
    func onlyTools() async throws {
        let w = try world()
        let question: JSONValue = ["tool_name": "AskUserQuestion", "tool_input": ["questions": [["question": "¿Sigo?"]]]]
        let plan: JSONValue = ["tool_name": "ExitPlanMode", "tool_input": ["plan": "1. Borrar todo"]]
        let long = HomeWorld.payload(String(repeating: "x", count: 20_000))
        for payload in [question, plan, long] {
            let hook = try PermissionHook(w, push, payload)
            w.store.handle([HiveEvent(sessionId: w.id(push), source: "claude", name: "PermissionRequest", payload: payload)])
            #expect(await waitUntil { hook.output == "" })
            #expect(w.runtime(push).status == .attention && w.runtime(push).permissionOffers.isEmpty)
        }
        #expect(w.runtime(push).permissionNote?.reason == .tooLong)
    }

    @Test("Con dos pedidos, contestar uno deja el otro esperando; el que quedó no se confunde con el que se contestó")
    func several() async throws {
        let w = try world()
        let rt = w.runtime(push)
        let first = try await w.ask(push, HomeWorld.payload("primero", ["agent_id": "a1", "agent_type": "Explore"]))
        let second = try await w.ask(push, HomeWorld.payload("segundo"))
        let offers = rt.permissionOffers
        #expect(offers.map { $0.details.parts[0].text } == ["primero", "segundo"])
        w.store.answerPermission(offers[1].id, of: w.id(push), allow: true)
        #expect(await waitUntil { second.output != nil })
        #expect(second.decision == "allow" && first.output == nil)
        #expect(await waitUntil { rt.permissionOffers.map(\.id) == [offers[0].id] })
        #expect(rt.status == .attention && rt.notice == "Pide permiso para Bash: primero")
        // El que se permitió termina de correr: el otro sigue pidiendo.
        w.store.handle([HiveEvent(sessionId: w.id(push), source: "claude", name: "PostToolUse", payload: HomeWorld.payload("segundo"))])
        #expect(rt.status == .attention && rt.permissionOffer?.id == offers[0].id)
        w.store.answerPermission(offers[0].id, of: w.id(push), allow: false)
        #expect(await waitUntil { first.output != nil })
        #expect(first.decision == "deny")
        #expect(await waitUntil { rt.status == .working })
    }

    /// Un pedido que no se ofrece en la tarjeta y queda frenado en la terminal.
    enum Stuck: CaseIterable { case long, question, plan, seen }

    private func leave(_ stuck: Stuck, in w: HomeWorld) async throws -> JSONValue {
        let payload: JSONValue = switch stuck {
        case .long: ["tool_name": "Write", "agent_id": "a1", "agent_type": "Explore",
                     "tool_input": ["file_path": "/code/app/a.php", "content": .string(String(repeating: "x\n", count: 500))]]
        case .question: ["tool_name": "AskUserQuestion", "tool_input": ["questions": [["question": "¿Sigo?"]]]]
        case .plan: ["tool_name": "ExitPlanMode", "tool_input": ["plan": "1. Borrar todo"]]
        case .seen: HomeWorld.payload("rm -rf storage")
        }
        if stuck == .seen {
            // La abriste, no contestaste y volviste al Inicio.
            let hook = try await w.ask(push, payload)
            w.store.select(.session(w.id(push)))
            w.store.activate(w.id(push))
            w.store.select(nil)
            #expect(await waitUntil { hook.output == "" })
        } else {
            let hook = try PermissionHook(w, push, payload)
            w.send(push, "PermissionRequest", payload)
            #expect(await waitUntil { hook.output == "" })
        }
        #expect(w.runtime(push).status == .attention && w.runtime(push).permissionOffer == nil)
        return payload
    }

    @Test("Con otro pedido frenado en la terminal, contestar este no la pone a trabajar: queda con el que falta", arguments: Stuck.allCases, [true, false])
    func anotherStuck(_ stuck: Stuck, allow: Bool) async throws {
        let w = try world()
        let rt = w.runtime(push)
        let first = try await leave(stuck, in: w)
        let notice = try #require(rt.notice), unseen = rt.unseen, cleared = w.world.notifier.cleared.count
        let ls = HomeWorld.payload("ls", ["agent_id": "a2", "agent_type": "Explore"])
        let hook = try await w.ask(push, ls)
        #expect(rt.permissionCount == 2 && rt.notice == "Pide permiso para Bash: ls")
        w.store.answerPermission(try #require(rt.permissionOffer).id, of: w.id(push), allow: allow)
        #expect(await waitUntil { hook.output != nil && rt.permissionOffers.isEmpty })
        #expect(hook.decision == (allow ? "allow" : "deny"))
        func isStuck() -> Bool {
            rt.status == .attention && rt.pendingPermission == PermissionRequestKey(payload: first) && rt.notice == notice
                && rt.unseen == unseen && w.world.notifier.cleared.count == cleared
        }
        #expect(isStuck())
        // El que contestaste termina, y otro trabaja: el primero sigue esperando.
        w.send(push, "PostToolUse", ls)
        w.send(push, "PostToolBatch", ["agent_id": "a2", "tool_calls": [ls]])
        w.send(push, "PreToolUse", HomeWorld.payload("git status", ["agent_id": "a2"]))
        #expect(isStuck())
        var batch: [String: JSONValue] = ["tool_calls": [first]]
        batch["agent_id"] = first["agent_id"]
        w.send(push, "PostToolBatch", .object(batch))
        #expect(rt.status == .working && !rt.unseen && rt.pendingPermission == nil)
    }

    @Test("También si lo que espera no dice qué herramienta es: un MCP que te pregunta algo")
    func unnamedStuck() async throws {
        let w = try world()
        let rt = w.runtime(push)
        w.send(push, "Notification", ["notification_type": "elicitation_dialog", "message": "¿Qué base uso?"])
        let hook = try await w.ask(push, HomeWorld.payload("ls", ["agent_id": "a2"]))
        w.store.answerPermission(try #require(rt.permissionOffer).id, of: w.id(push), allow: true)
        #expect(await waitUntil { hook.output != nil && rt.permissionOffers.isEmpty })
        #expect(rt.status == .attention && rt.notice == "¿Qué base uso?" && rt.unseen)
        w.send(push, "PostToolUse", ["tool_name": "mcp__tienda__migrar", "tool_input": [:]])
        #expect(rt.status == .working)
    }

    @Test("Si se resuelve uno sin que lo contestes, queda el de antes; uno que ya se resolvió no vuelve")
    func settledOutside() async throws {
        let w = try world()
        let rt = w.runtime(push)
        let long = try await leave(.long, in: w)
        let old = HomeWorld.payload("npm test", ["agent_id": "a3"])
        w.send(push, "PermissionRequest", old)
        // El mismo comando que otro agente, que lo pide para él.
        let same = HomeWorld.payload("ls", ["agent_id": "a2"])
        w.send(push, "PermissionRequest", same)
        w.send(push, "PostToolBatch", ["agent_id": "a3", "tool_calls": [old]])
        w.send(push, "PostToolUse", HomeWorld.payload("ls"))
        #expect(rt.status == .attention && rt.notice == "Pide permiso para Bash: ls")
        w.send(push, "PostToolBatch", ["agent_id": "a2", "tool_calls": [same]])
        #expect(rt.status == .attention && rt.pendingPermission == PermissionRequestKey(payload: long))
        #expect(rt.notice?.hasSuffix("a.php") == true && rt.permissionNote?.reason == .tooLong)
        // Terminó el turno: no queda nada de antes para lo que pida después.
        w.send(push, "Stop", ["last_assistant_message": "Listo."])
        #expect(rt.status == .waiting)
        let hook = try await w.ask(push, HomeWorld.payload("pwd"))
        w.store.answerPermission(try #require(rt.permissionOffer).id, of: w.id(push), allow: true)
        #expect(await waitUntil { hook.decision == "allow" && rt.status == .working })
    }

    @Test("Si la archivaste con algo frenado, al volver a abrirla no queda nada de antes")
    func reopened() async throws {
        let w = try world()
        let rt = w.runtime(push)
        _ = try await leave(.long, in: w)
        w.store.archive(w.id(push))
        w.store.unarchive(w.id(push))
        w.store.relaunch(w.id(push))
        #expect(rt.isRunning && rt.pendingPermission == nil)
        let hook = try await w.ask(push, HomeWorld.payload("ls"))
        #expect(rt.permissionCount == 1)
        w.store.answerPermission(try #require(rt.permissionOffer).id, of: w.id(push), allow: true)
        #expect(await waitUntil { hook.decision == "allow" && rt.status == .working })
    }

    @Test("Lo que contestaste en la terminal ya no cuenta como frenado; elegir con las flechas no es contestar", arguments: ["1", "\u{1B}[B"])
    func typedAnswer(key: String) async throws {
        let w = try world()
        let rt = w.runtime(push)
        _ = try await leave(.seen, in: w)
        w.store.userInput(w.id(push), Array(key.utf8)[...])
        let hook = try await w.ask(push, HomeWorld.payload("ls", ["agent_id": "a2"]))
        #expect(rt.permissionCount == (key == "1" ? 1 : 2))
        w.store.answerPermission(try #require(rt.permissionOffer).id, of: w.id(push), allow: true)
        #expect(await waitUntil { hook.output != nil && rt.permissionOffers.isEmpty })
        #expect(rt.status == (key == "1" ? .working : .attention))
    }

    @Test("Con el ajuste apagado vale el último pedido, como siempre")
    func offKeepsOnlyTheLast() async throws {
        let w = try HomeWorld.busy()
        w.set(push, .working)
        let ls = HomeWorld.payload("ls", ["agent_id": "a2"])
        w.send(push, "PermissionRequest", HomeWorld.payload("rm -rf storage"))
        w.send(push, "PermissionRequest", ls)
        w.send(push, "PostToolBatch", ["agent_id": "a2", "tool_calls": [ls]])
        #expect(w.runtime(push).status == .working)
    }

    @Test("Un aviso atrasado de lo anterior no suelta el pedido nuevo")
    func lateEvent() async throws {
        let w = try world()
        let rt = w.runtime(push)
        w.store.handle([HiveEvent(sessionId: w.id(push), source: "claude", name: "PermissionRequest", payload: HomeWorld.payload("uno"))])
        #expect(rt.status == .attention)
        // El hook del segundo llega antes que los avisos de que el primero terminó.
        let hook = try PermissionHook(w, push, HomeWorld.payload("dos"))
        #expect(await waitUntil { rt.permissionOffers.count == 1 })
        w.store.handle([HiveEvent(sessionId: w.id(push), source: "claude", name: "PostToolUse", payload: HomeWorld.payload("uno"))])
        #expect(rt.status == .working && rt.permissionOffers.count == 1 && rt.permissionOffer == nil)
        w.store.handle([HiveEvent(sessionId: w.id(push), source: "claude", name: "PermissionRequest", payload: HomeWorld.payload("dos"))])
        #expect(rt.permissionOffer?.details.parts.first?.text == "dos" && hook.output == nil)
        // El turno termina: nada queda esperando.
        w.store.handle([HiveEvent(sessionId: w.id(push), source: "claude", name: "Stop", payload: ["last_assistant_message": "Listo."])])
        #expect(await waitUntil { hook.output == "" })
    }

    @Test("Apagar el ajuste, detener la sesión o cerrar Havebee sueltan el pedido en el momento", arguments: ["ajuste", "detener", "cerrar"])
    func letsGo(how: String) async throws {
        let w = try world()
        let hook = try await w.ask(push, HomeWorld.payload("rm -rf storage"))
        let offer = try #require(w.runtime(push).permissionOffer)
        switch how {
        case "ajuste":
            w.world.settings.answersPermissions = false
            // Todavía a la vista, pero ya no contesta.
            w.store.answerPermission(offer.id, of: w.id(push), allow: true)
            w.store.tick()
            #expect(w.store.permissionDesk == nil)
        case "detener": w.store.setStatus(w.runtime(push), .stopping(restarting: false), quiet: true)
        default: w.store.shutdown()
        }
        #expect(await waitUntil { hook.output != nil })
        #expect(hook.output == "" && w.runtime(push).permissionOffers.isEmpty)
        #expect(FileManager.default.fileExists(atPath: w.world.paths.permissionsDir.appendingPathComponent("hive.sock").path) == (how == "detener"))
    }

    @Test("«Responder a varias» no contesta permisos")
    func replyToMany() async throws {
        let w = try world()
        let sent = w.record(push)
        let hook = try await w.ask(push, HomeWorld.payload("rm -rf storage"))
        #expect(w.store.replyCandidates.first { $0.id == w.id(push) }?.gate == .permission)
        #expect(w.store.reply("1", to: [w.id(push)]).isEmpty)
        #expect(sent().isEmpty && hook.output == nil && w.runtime(push).permissionOffer != nil)
    }
}

@MainActor
@Suite("Permisos desde el Inicio: la tarjeta", .serialized)
struct HomePermissionViewTests {
    private let push = "Notificaciones push"
    private static let script = """
    set -euo pipefail
    cd /Users/yo/code/app-movil
    php artisan down --retry=60

    mysqldump --single-transaction tienda pedidos pagos clientes productos > storage/respaldo-de-antes-de-migrar.sql
    php artisan migrate --force --path=database/migrations/2026_10_02_000000_cambia_los_pagos_a_la_v2.php
    php artisan db:seed --class=PermisosSeeder --force
    php artisan queue:restart
    curl -fsS https://ejemplo.com/avisos -d estado=listo
    php artisan up
    rm -rf storage/logs/*
    """

    /// Dónde quedan los botones de la primera tarjeta con un comando de dos renglones, y con uno que no entra.
    private static let reject = CGPoint(x: 78, y: 323), allow = CGPoint(x: 173, y: 323)
    private static let allowLong = CGPoint(x: 173, y: 441)
    private static let short = "php artisan migrate --force && php artisan db:seed --class=PermisosSeeder"

    private func bench() async throws -> (HomeWorld, HomeBench) {
        let w = try HomeWorld.busy()
        w.set(push, .working)
        try w.answersPermissions()
        return (w, try await HomeBench(w))
    }

    /// Las dos sesiones siguen esperando, sin que se haya abierto ninguna.
    private func untouched(_ w: HomeWorld, _ hooks: PermissionHook...) -> Bool {
        hooks.allSatisfy { $0.output == nil } && w.store.selection == nil && w.store.runtimes.values.allSatisfy { $0.permissionOffer?.answer == nil }
    }

    @Test("Con el mouse: recién aparecida no cuenta, ni un doble clic, ni Enter, ni Espacio; un clic solo, sí")
    func clicks() async throws {
        let (w, bench) = try await bench()
        // Con el mouse justo ahí cuando aparece. En una máquina cargada estos clics pueden llegar pasado el medio segundo, y
        // ahí valen: se prueba con otro pedido hasta que lleguen a tiempo.
        var hook: PermissionHook, inTime = false, tries = 0
        repeat {
            if tries > 0 {
                w.store.select(nil)
                w.send(push, "Stop", ["last_assistant_message": "Listo."])
                w.set(push, .working)
            }
            tries += 1
            hook = try PermissionHook(w, push, HomeWorld.payload(Self.short))
            w.send(push, "PermissionRequest", HomeWorld.payload(Self.short))
            var lastWithout = ProcessInfo.processInfo.systemUptime
            #expect(await waitUntil {
                if w.runtime(push).permissionOffer != nil { return true }
                lastWithout = ProcessInfo.processInfo.systemUptime
                return false
            })
            try await bench.pause(60)
            try await bench.click(Self.allow.x, Self.allow.y)
            try await bench.click(Self.reject.x, Self.reject.y)
            inTime = ProcessInfo.processInfo.systemUptime - lastWithout < HomePermissionView.delay
        } while !inTime && tries < 40
        #expect(inTime && untouched(w, hook))
        try await bench.pause(700)
        // El segundo de un doble clic, y uno sobre el pedido, que tampoco abre la sesión.
        try await bench.click(Self.allow.x, Self.allow.y, count: 2)
        try await bench.click(204, 272)
        try await bench.click(330, 323)
        // El teclado, aunque el último clic haya sido en la tarjeta.
        try await bench.enter()
        try await bench.key(" ", code: 49)
        try await bench.key("\t", code: 48)
        try await bench.key(" ", code: 49)
        try await bench.enter()
        #expect(untouched(w, hook))
        try await bench.click(Self.allow.x, Self.allow.y)
        #expect(await waitUntil { hook.output != nil })
        #expect(hook.decision == "allow" && w.store.selection == nil)
        #expect(await waitUntil { w.runtime(push).status == .working })
    }

    @Test("«Rechazar» le dice que no a ese pedido, y el que sigue aparece con los botones apagados")
    func rejectThenNext() async throws {
        let (w, bench) = try await bench()
        let first = try await w.ask(push, HomeWorld.payload(Self.short))
        // Mide lo mismo, así que sus botones quedan justo donde estaban los del primero.
        let second = try await w.ask(push, HomeWorld.payload(Self.short.replacingOccurrences(of: "PermisosSeeder", with: "UsuariosSeeder")))
        try await bench.pause(700)
        try await bench.picture("inicio-permisos-dos")
        try await bench.click(Self.reject.x, Self.reject.y)
        #expect(await waitUntil { first.output != nil && w.runtime(push).permissionOffers.count == 1 })
        #expect(first.decision == "deny")
        // Otro clic en el mismo lugar cae en el pedido nuevo: no vale.
        try await bench.click(Self.allow.x, Self.allow.y)
        #expect(untouched(w, second) && w.runtime(push).status == .attention)
        try await bench.pause(700)
        try await bench.picture("inicio-permisos-segundo")
        try await bench.click(Self.allow.x, Self.allow.y)
        #expect(await waitUntil { second.output != nil })
        #expect(second.decision == "allow")
    }

    @Test("Un pedido que no entra se puede permitir recién después de recorrerlo entero; saltar al final no alcanza")
    func mustBeRead() async throws {
        let (w, bench) = try await bench()
        let hook = try await w.ask(push, HomeWorld.payload(Self.script))
        try await bench.pause(700)
        func click() async throws {
            try await bench.pause(100)
            try await bench.click(Self.allowLong.x, Self.allowLong.y)
        }
        try await click()
        #expect(untouched(w, hook))
        let scroll = try #require(bench.scrolls.first { $0.frame.height == HomePermissionView.maxTextHeight })
        let height = try #require(scroll.documentView?.frame.height), end = height - scroll.frame.height
        #expect(end > 100)
        func move(to y: CGFloat) async throws {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await bench.pause(60)
        }
        try await move(to: end)
        try await bench.picture("inicio-permisos-salto")
        try await click()
        #expect(untouched(w, hook))
        for y in stride(from: end, through: 0, by: -60) { try await move(to: y) }
        try await move(to: 0)
        try await bench.pause(700)
        // Ya leído, el renglón que lo pedía se fue: los botones subieron.
        try await bench.picture("inicio-permisos-leido")
        try await bench.click(Self.allowLong.x, Self.allowLong.y - 24)
        #expect(await waitUntil { hook.output != nil })
        #expect(hook.decision == "allow")
    }

    @Test("Si la tarjeta cambia de lugar debajo del mouse, el clic no vale para la que quedó ahí")
    func moves() async throws {
        // Como en `clicks`: con la máquina cargada los clics pueden llegar pasado el medio segundo, y ahí valen.
        var inTime = false, tries = 0
        while !inTime && tries < 20 {
            inTime = try await clicksWhatMoved()
            tries += 1
        }
        #expect(inTime)
    }

    /// Falso si los clics llegaron tarde. Cada intento suelta su ventana al volver: hay un solo mouse para todas las pruebas.
    private func clicksWhatMoved() async throws -> Bool {
        let (w, bench) = try await bench()
        let api = try await w.ask("Migrá la API de pagos a la v2", HomeWorld.payload(Self.short))
        try await bench.pause(700)
        // Otra más reciente se pone primera y ocupa su lugar.
        let before = ProcessInfo.processInfo.systemUptime
        let push = try await w.ask(push, HomeWorld.payload(Self.short))
        try await bench.pause(60)
        try await bench.click(Self.allow.x, Self.allow.y)
        // La que se corrió tampoco vale hasta que se quede quieta.
        try await bench.click(Self.allow.x + 360, Self.allow.y)
        guard ProcessInfo.processInfo.systemUptime - before < HomePermissionView.delay else { return false }
        #expect(untouched(w, api, push))
        try await bench.pause(700)
        try await bench.click(Self.allow.x + 360, Self.allow.y)
        #expect(await waitUntil { api.output != nil })
        #expect(api.decision == "allow" && push.output == nil)
        return true
    }

    @Test("Mientras escribís una respuesta no se corre nada: el permiso espera, y «Ver el pedido» pliega sin perder lo escrito")
    func whileReplying() async throws {
        let (w, bench) = try await bench()
        w.store.openHomeReply(w.id("Agregá validación de stock"))
        #expect(await waitUntil { bench.isWriting })
        try await bench.type("dale")
        try await bench.pause(200)
        let field = bench.field
        let hook = try await w.ask(push, HomeWorld.payload(Self.short))
        try await bench.pause(700)
        #expect(bench.field == field && bench.isWriting)
        try await bench.picture("inicio-permisos-escribiendo")
        #expect(await waitUntil { w.store.homeReplies.text == "dale" })
        // Sigue en su grupo, el de la segunda fila, con «Ver el pedido» donde las otras tienen «Responder».
        try await bench.click(320, 463)
        #expect(await waitUntil { w.store.homeReplies.openId == nil })
        #expect(w.store.homeReplies.hasDraft(w.id("Agregá validación de stock")))
        try await bench.pause(700)
        #expect(untouched(w, hook))
        try await bench.click(Self.allow.x, Self.allow.y)
        #expect(await waitUntil { hook.output != nil })
        #expect(hook.decision == "allow")
    }

    @Test("Un clic que la app atiende tarde, o de antes de que se viera, no contesta nada")
    func deliberate() throws {
        let defaults = SnapshotDefaults().defaults
        func event(_ type: NSEvent.EventType, at time: TimeInterval, count: Int = 1) throws -> NSEvent {
            if type == .keyDown {
                return try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: time, windowNumber: 0, context: nil,
                                                     characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
            }
            return try #require(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: time, windowNumber: 0, context: nil,
                                                   eventNumber: 0, clickCount: count, pressure: 0))
        }
        func isDeliberate(_ event: NSEvent?, now: TimeInterval) -> Bool {
            HomeReplies(defaults: defaults, currentEvent: { event }).isDeliberate(since: 100, now: now)
        }
        #expect(isDeliberate(try event(.leftMouseUp, at: 101), now: 101))
        #expect(!isDeliberate(try event(.leftMouseUp, at: 99.9), now: 105)) // la app estuvo trabada cinco segundos
        #expect(!isDeliberate(try event(.leftMouseUp, at: 101, count: 2), now: 101))
        #expect(!isDeliberate(try event(.keyDown, at: 101), now: 101))
        // VoiceOver no manda eventos: vale lo mismo que para el mouse, medio segundo a la vista.
        #expect(isDeliberate(nil, now: 100) && !isDeliberate(nil, now: 99))
        #expect(isDeliberate(try event(.keyDown, at: 90), now: 101))
    }

    @Test("Capturas: con otro que se contesta solo en la terminal dice «1 de 2», y al contestar queda ese")
    func anotherStuck() async throws {
        let (w, bench) = try await bench()
        let write: JSONValue = ["tool_name": "Write", "agent_id": "a1", "agent_type": "Explore",
                                "tool_input": ["file_path": "/code/tienda/informe.md", "content": .string(String(repeating: "x\n", count: 500))]]
        let long = try PermissionHook(w, push, write)
        w.send(push, "PermissionRequest", write)
        #expect(await waitUntil { long.output == "" })
        let hook = try await w.ask(push, HomeWorld.payload(Self.short, ["agent_id": "a2", "agent_type": "Explore"]))
        try await bench.pause(700)
        try await bench.picture("inicio-permisos-otro-frenado")
        w.store.answerPermission(try #require(w.runtime(push).permissionOffer).id, of: w.id(push), allow: true)
        #expect(await waitUntil { hook.output != nil && w.runtime(push).permissionOffers.isEmpty })
        #expect(w.runtime(push).status == .attention && w.runtime(push).permissionNote?.key == w.runtime(push).pendingPermission)
        try await bench.pause(300)
        try await bench.picture("inicio-permisos-queda-el-otro")
    }

    @Test("Capturas: un comando corto, uno largo sin leer entero y un cambio en un archivo")
    func snapshots() async throws {
        let w = try HomeWorld.busy()
        w.set(push, .working)
        try w.answersPermissions()
        let one = try await w.ask(push, HomeWorld.payload(Self.short))
        let two = try await w.ask("Migrá la API de pagos a la v2", HomeWorld.payload(Self.script, ["agent_id": "a1", "agent_type": "Explore"]))
        let edit: JSONValue = ["tool_name": "Edit", "tool_input": ["file_path": "/code/panel/app/Models/Order.php", "old_string": "$this->total", "new_string": "$this->total()"]]
        let three = try await w.ask("Cambiá el hero", edit)
        let bench = try await HomeBench(w)
        try await bench.pause(900)
        try await bench.picture("inicio-permisos-1920")
        withExtendedLifetime([one, two, three]) {}
    }

    @Test("Capturas: ventana angosta, y lo que dice cuando ya no se contesta desde ahí")
    func narrowAndNotes() async throws {
        let w = try HomeWorld.busy()
        w.set(push, .working)
        try w.answersPermissions()
        let seen = try await w.ask(push, HomeWorld.payload(Self.short))
        let waiting = try await w.ask("Migrá la API de pagos a la v2", HomeWorld.payload(Self.script))
        w.store.withdrawPermissions(w.runtime(push), .seen)
        #expect(await waitUntil { seen.output == "" })
        let bench = try await HomeBench(w, size: CGSize(width: 720, height: 900))
        try await bench.pause(900)
        try await bench.picture("inicio-permisos-angosto")
        withExtendedLifetime(waiting) {}
    }
}
