import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
extension AgentNoticeWorld {
    /// Lo que Claude informa de sus límites en esa sesión (lo guarda su statusLine).
    func reportUsage(_ session: Session, fiveHours: (percent: Double, hours: Double)? = nil, week: (percent: Double, hours: Double)? = nil) throws {
        var limits: [String] = []
        for (key, limit) in [("five_hour", fiveHours), ("seven_day", week)] {
            guard let limit else { continue }
            let resets = Int(world.now.addingTimeInterval(limit.hours * 3600).timeIntervalSince1970)
            limits.append(#""\#(key)":{"used_percentage":\#(limit.percent),"resets_at":\#(resets)}"#)
        }
        try FileManager.default.createDirectory(at: world.paths.usageDir, withIntermediateDirectories: true)
        try "{\"context_window\":{\"used_percentage\":50},\"rate_limits\":{\(limits.joined(separator: ","))}}"
            .write(to: world.paths.usageDir.appendingPathComponent("\(session.id.uuidString).json"), atomically: true, encoding: .utf8)
    }

    func hitLimit(_ session: Session) {
        event(session, "StopFailure", ["error": "rate_limit", "last_assistant_message": "You've hit your session limit · resets 3pm"])
    }

    /// Pasan los segundos con la Mac despierta.
    func wait(seconds: Int) {
        for _ in 0..<seconds {
            world.advance(1)
            store.tick()
        }
    }

    /// Los textos con la hora dependen de la zona de esta computadora.
    func releaseText(hours: Double, alone: Bool) -> String {
        "Llegaste al límite de uso. "
            + UsageReader.resetText(world.now.addingTimeInterval(hours * 3600), now: world.now).replacingOccurrences(of: "se reinicia", with: "Se libera")
            + (alone ? " y Claude sigue solo." : ": ahí escribile para seguir.")
    }
}

@MainActor
@Suite("Store: Claude en pausa por el límite de uso")
struct StoreUsagePauseTests {
    @Test("Varias en pausa a la vez: la hora que informa una más tarde les llega a todas")
    func severalPaused() throws {
        let w = AgentNoticeWorld()
        let sessions = try (0..<3).map { _ in try w.open(.claude) }
        w.hitLimit(sessions[0].0)
        w.hitLimit(sessions[1].0)
        w.wait(seconds: 4)
        w.hitLimit(sessions[2].0)
        let unknown = sessions[0].1.notice
        #expect(sessions.allSatisfy { $0.1.status == .paused && $0.1.notice == unknown })
        try w.reportUsage(sessions[1].0, fiveHours: (100, 2), week: (30, 100))
        w.wait(seconds: 5)
        #expect(sessions.allSatisfy { $0.1.notice == unknown })
        w.wait(seconds: 1)
        // Las dos que se pausaron juntas, en el mismo segundo; la otra, cuando le toca.
        #expect(sessions.map { $0.1.notice != unknown } == [true, true, false])
        #expect(sessions[0].1.notice?.contains("Se libera") == true && sessions[0].1.notice == sessions[1].1.notice)
        w.wait(seconds: 4)
        #expect(sessions[2].1.notice == sessions[0].1.notice)
    }

    @Test("Si sigue solo: «En pausa» con la hora, sin aviso, globito, ⌘J ni permiso pendiente")
    func calmPause() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "Stop", ["last_assistant_message": "Listo el checkout."])
        w.store.select(.session(session.id))
        w.store.activate(session.id)
        w.store.select(nil)
        let posts = w.world.notifier.posts.count
        w.event(session, "UserPromptSubmit", ["prompt": "Ahora el carrito"])
        try w.reportUsage(session, fiveHours: (100, 2), week: (30, 100))
        w.hitLimit(session)

        #expect(rt.status == .paused)
        #expect(rt.notice == w.releaseText(hours: 2, alone: true))
        #expect(rt.status.explained(by: rt.notice)?.hasPrefix("En pausa: Llegaste al límite de uso. Se libera ") == true)
        w.wait(seconds: 60)
        #expect(!rt.unseen && w.world.badge == nil)
        #expect(w.world.notifier.posts.count == posts)
        #expect(try w.activity == Activity())
        #expect(w.store.permissionCount == 0 && w.store.pausedCount == 1)
        #expect(!HiveNavigator.waitingCandidates(w.store).contains { $0.sessionId == session.id && ($0.unseen || $0.needsPermission) })
        // El texto del límite no queda como una respuesta de Claude.
        #expect(try w.current(session).lastMessage == "Listo el checkout.")
        #expect(w.store.history.load(session.id).last?.text == "⚠︎ Se cortó: rate_limit")
        // La tarea a medias sigue pendiente.
        #expect(try w.current(session).pendingWork != nil)

        // Claude sigue solo cuando se libera: manda su propio pedido.
        w.event(session, "UserPromptSubmit", ["prompt": "Continue", "source": "system"])
        #expect(rt.status == .working && rt.notice == nil)
    }

    @Test("Si falta más de un día, avisa una vez que no sigue solo; el aviso solo se abre")
    func weeklyLimit() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        try w.reportUsage(session, fiveHours: (20, 2), week: (100, 72))
        w.hitLimit(session)
        let text = w.releaseText(hours: 72, alone: false)
        #expect(rt.notice == text)
        w.wait(seconds: 60)
        #expect(w.world.notifier.posts.map(\.body) == [text])
        let post = try #require(w.world.notifier.posts.last)
        #expect(post.subtitle.hasSuffix(" · En pausa") && post.kind == .info)
        #expect(!rt.unseen && w.world.badge == nil)
    }

    @Test("Con la espera apagada en Claude, no dice que sigue solo")
    func autoContinueOff() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        try #"{"autoContinueAtUsageLimit": false}"#
            .write(to: w.world.agents.claudeConfigDir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        try w.reportUsage(session, fiveHours: (100, 2))
        w.hitLimit(session)
        #expect(rt.notice == w.releaseText(hours: 2, alone: false))
    }

    @Test("Sin datos de uso no inventa la hora; si llegan un rato después, la muestra y no avisa")
    func lateUsage() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        w.hitLimit(session)
        #expect(rt.notice == "Llegaste al límite de uso. Fijate en la terminal cuándo se libera; si no lo dice, reintentá en un rato.")
        w.wait(seconds: 5)
        try w.reportUsage(session, fiveHours: (100, 1))
        let text = w.releaseText(hours: 1, alone: true)
        w.wait(seconds: 5)
        #expect(rt.notice == text)
        w.wait(seconds: 30)
        #expect(w.world.notifier.posts.isEmpty)
    }

    @Test("La hora vale aunque la haya informado otra sesión de Claude: el límite es de la cuenta", arguments: [false, true])
    func reportedByAnotherSession(rewritten: Bool) throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        let (other, _) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        try w.reportUsage(session, fiveHours: (88, 2), week: (30, 100))
        try w.reportUsage(other, fiveHours: (100, 2), week: (31, 100))
        // Claude puede volver a escribir lo mismo de antes sin haber preguntado de nuevo.
        if rewritten { try w.reportUsage(session, fiveHours: (88, 2), week: (30, 100)) }
        let text = w.releaseText(hours: 2, alone: true)
        w.hitLimit(session)
        #expect(rt.notice == text)
        w.wait(seconds: 60)
        #expect(rt.status == .paused && w.world.notifier.posts.isEmpty)
    }

    @Test("Sin datos, avisa una vez; si la estás mirando, no hace falta")
    func unknownRelease() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        w.hitLimit(session)
        w.wait(seconds: 60)
        #expect(w.world.notifier.posts.map(\.body) == ["Llegaste al límite de uso. Fijate en la terminal cuándo se libera; si no lo dice, reintentá en un rato."])

        w.world.appActive = true
        w.store.select(.session(session.id))
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        w.hitLimit(session)
        w.wait(seconds: 60)
        #expect(rt.status == .paused && w.world.notifier.posts.count == 1)
    }

    func quota(_ change: String, in session: Session, _ w: AgentNoticeWorld) {
        w.event(session, "Notification", ["notification_type": .string("quota_auto_resume_\(change)"), "message": "Usage limit"])
    }

    @Test("Se liberó con la Mac dormida: avisa que apretes Enter, y la tarea sigue pendiente hasta que la sigas")
    func needsEnter() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        try w.reportUsage(session, fiveHours: (100, 2))
        w.hitLimit(session)
        w.wait(seconds: 30)
        w.world.advance(9 * 3600) // toda la noche dormida
        w.wait(seconds: 3)
        #expect(rt.status == .paused && w.world.notifier.posts.isEmpty)

        quota("stale", in: session, w)
        let text = "El límite ya se liberó: apretá Enter para seguir."
        #expect(rt.status == .waiting && rt.unseen && rt.notice == text)
        #expect(w.world.badge == "1")
        let post = try #require(w.world.notifier.posts.last)
        #expect(w.world.notifier.posts.count == 1)
        #expect(post.body == text && post.subtitle.hasSuffix(" · Tu turno") && post.kind == .turn)
        #expect(try w.current(session).pendingWork != nil)
        // Ni se repite ni lo pisa la regla del límite liberado.
        quota("stale", in: session, w)
        w.wait(seconds: 400)
        #expect(w.world.notifier.posts.count == 1 && rt.notice == text)

        w.store.userInput(session.id, [13][...])
        #expect(rt.status == .working && rt.notice == nil && !rt.unseen)
    }

    @Test("Si Claude deja de esperar, lo dice una vez y sigue en pausa; al liberarse, avisa que ya podés seguir")
    func cancelled() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        try w.reportUsage(session, fiveHours: (100, 1))
        w.hitLimit(session)
        let text = w.releaseText(hours: 1, alone: false)
        w.wait(seconds: 30)
        #expect(w.world.notifier.posts.isEmpty)
        quota("disabled", in: session, w)
        #expect(rt.status == .paused && rt.notice == text)
        w.wait(seconds: 30)
        #expect(w.world.notifier.posts.map(\.body) == [text])

        w.world.advance(3600)
        w.wait(seconds: 30)
        let released = "El límite ya se liberó: escribile para seguir."
        #expect(rt.status == .waiting && rt.notice == released)
        #expect(w.world.notifier.posts.map(\.body) == [text, released])
        #expect(try w.current(session).pendingWork != nil)
    }

    @Test("Si deja de esperar con el límite ya liberado, avisa una sola vez")
    func cancelledAfterRelease() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        try w.reportUsage(session, fiveHours: (100, 1))
        w.hitLimit(session)
        w.world.advance(3700)
        quota("disabled", in: session, w)
        w.wait(seconds: 400)
        #expect(rt.status == .waiting)
        #expect(w.world.notifier.posts.map(\.body) == ["El límite ya se liberó: escribile para seguir."])
    }

    @Test("Si iba a seguir solo y no siguió, también avisa, pero después de darle un rato")
    func neverResumed() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        try w.reportUsage(session, fiveHours: (100, 1))
        w.hitLimit(session)
        w.world.advance(3600)
        w.wait(seconds: AppStore.resumeGrace - 5)
        #expect(rt.status == .paused && w.world.notifier.posts.isEmpty)
        w.wait(seconds: 10)
        #expect(rt.status == .waiting)
        #expect(w.world.notifier.posts.map(\.body) == ["El límite ya se liberó: escribile para seguir."])
    }

    @Test("Si con más de un día por delante elegiste en Claude que espere, al liberarse le da un rato antes de avisar")
    func waitChosenInMenu() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        try w.reportUsage(session, week: (100, 30))
        w.hitLimit(session)
        w.wait(seconds: 20)
        #expect(w.world.notifier.posts.count == 1) // que no sigue solo
        w.store.userInput(session.id, [13][...])
        w.world.advance(30 * 3600)
        w.wait(seconds: 60)
        #expect(rt.status == .paused && w.world.notifier.posts.count == 1)
        // Claude sigue solo: no hay nada más que avisar.
        w.event(session, "UserPromptSubmit", ["prompt": "Continue", "source": "system"])
        #expect(rt.status == .working && w.world.notifier.posts.count == 1)

        // Si lo que elegiste era otra cosa y no siguió, lo dice igual, un rato después.
        try w.reportUsage(session, week: (100, 30))
        w.hitLimit(session)
        w.store.userInput(session.id, [13][...])
        w.world.advance(30 * 3600)
        w.wait(seconds: AppStore.resumeGrace + 5)
        #expect(rt.status == .waiting && rt.notice == "El límite ya se liberó: escribile para seguir.")
    }

    @Test("Esc con el aviso de que se liberó: ya no hay nada que explicar ni pendiente")
    func dismissReleased() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        w.hitLimit(session)
        quota("stale", in: session, w)
        w.store.userInput(session.id, [0x1B][...])
        #expect(rt.status == .waiting && rt.notice == nil)
        #expect(try w.current(session).pendingWork == nil)
    }

    @Test("En pausa, Enter no la da por trabajando (puede ser el menú de Claude); Esc cancela la espera")
    func input() throws {
        let w = AgentNoticeWorld()
        let (session, rt) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        w.hitLimit(session)
        w.store.userInput(session.id, [13][...])
        w.wait(seconds: 30)
        #expect(rt.status == .paused)
        w.store.userInput(session.id, [0x1B][...])
        #expect(rt.status == .waiting && rt.notice == nil && !rt.unseen)
        #expect(try w.current(session).pendingWork == nil)
    }

    @Test("Cortarla en pausa pregunta (la tarea quedó a medias); cambiar de IA no, y al salir se cuenta")
    func interrupting() throws {
        let w = AgentNoticeWorld()
        let (session, _) = try w.open(.claude)
        w.event(session, "UserPromptSubmit", ["prompt": "Hola"])
        w.hitLimit(session)
        #expect(w.store.interruptConfirmation(.stop, of: session.id)?.title.hasSuffix("está en pausa") == true)
        #expect(w.store.interruptConfirmation(.switchAgent, of: session.id) == nil)
        var asked: [String] = []
        _ = HiveAppDelegate.terminateReply(store: w.store) { asked.append($0); return false }
        #expect(asked == ["Hay una sesión en pausa por el límite de uso"])
        #expect(QuitWarning.message(working: 1, commands: 0, paused: 2) == "Hay una sesión trabajando y 2 sesiones en pausa por el límite de uso")
    }

    @Test("La tarjeta, la barra de la sesión y el Inicio muestran la pausa sin alarma")
    func views() async throws {
        let w = AgentNoticeWorld()
        let (paused, rt) = try w.open(.claude)
        let (failed, _) = try w.open(.claude)
        for session in [paused, failed] { w.event(session, "UserPromptSubmit", ["prompt": "Sumá el descuento por cantidad"]) }
        let (released, releasedRt) = try w.open(.claude)
        w.event(released, "UserPromptSubmit", ["prompt": "Migrá los pedidos viejos"])
        w.hitLimit(released)
        quota("stale", in: released, w)
        try w.reportUsage(paused, fiveHours: (100, 2))
        w.hitLimit(paused)
        w.event(failed, "StopFailure", ["error": "server_error"])
        #expect(SessionCard.borderColor(StatusStyle.of(status: rt.status, unseen: false, kind: .claude)) == nil)
        let notice = try #require(rt.notice), releasedNotice = try #require(releasedRt.notice)
        let view = VStack(spacing: 0) {
            HomeView()
            SessionNoticeBar(status: .paused, notice: notice)
            SessionNoticeBar(status: .waiting, notice: releasedNotice)
        }
        .environment(w.store)
        let defaults = SnapshotDefaults()
        for rep in await Snapshot.render(view, size: CGSize(width: 980, height: 460), name: "avisos-02-en-pausa", defaults: defaults.defaults) {
            #expect(Snapshot.distinctColors(rep) > 3)
        }
    }
}
