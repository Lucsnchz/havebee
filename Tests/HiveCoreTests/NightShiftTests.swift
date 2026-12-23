import Foundation
import Testing
@testable import HiveCore

/// Una noche de mentira: el reloj avanza de a pasos y cada encargo hace lo que dice su guion.
private struct Night {
    var shift = NightShift()
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var isPlugged = true
    var budgets: [SessionKind: NightShift.Budget] = [.claude: .init(weekly: 10), .codex: .init(weekly: 5)]
    var sights: [UUID: ErrandSight] = [:]
    var log: [ErrandOrder] = []

    init(_ kinds: [SessionKind]) {
        let project = UUID()
        shift.errands = kinds.enumerated().map { Errand(projectId: project, kind: $1, start: SessionStart(prompt: "Tarea \($0 + 1)")) }
        shift.begin(now: now)
    }

    var ids: [UUID] { shift.errands.map(\.id) }
    var phases: [Errand.Phase] { shift.errands.map(\.phase) }

    /// Pasan `seconds` segundos de a uno.
    @discardableResult
    mutating func run(_ seconds: Int = 1) -> [ErrandOrder] {
        var orders: [ErrandOrder] = []
        for _ in 0..<seconds {
            now += 1
            orders += shift.step(.init(now: now, isPlugged: isPlugged, sights: sights, budgets: budgets))
        }
        log += orders
        return orders
    }

    /// La Mac duerme: el reloj avanza sin que nadie mire.
    mutating func sleep(_ seconds: TimeInterval) { now += seconds }

    /// Lleva el encargo `index` de recién elegido a trabajando.
    mutating func start(_ index: Int) {
        run()
        sights[ids[index]] = .ready
        run()
        shift.change(ids[index]) { $0.opened(session: UUID()) }
        sights[ids[index]] = .working
        run()
    }

    /// Cuántas veces se abrió una sesión con el pedido de cada encargo.
    var launches: [Int] { ids.map { id in log.count { $0 == .launch(id) } } }
}

struct NightShiftTests {
    @Test func doesThemOneAtATimeAndInOrder() {
        var night = Night([.claude, .codex, .claude])
        for index in 0..<3 {
            night.start(index)
            #expect(night.phases[index] == .working)
            night.run(60)
            #expect(night.shift.errands.count(where: \.isBusy) == 1)
            night.sights[night.ids[index]] = .finished(question: nil)
            night.run()
        }
        #expect(night.phases == [.done, .done, .done])
        #expect(night.launches == [1, 1, 1])
        #expect(night.log.last == .ended)
        #expect(!night.shift.isOn && night.shift.ending == nil)
    }

    @Test func aPermissionOrAQuestionWaitsForYouAndTheNextOneStarts() {
        for sight in [ErrandSight.permission("Bash: rm -rf build"), .finished(question: "¿Lo subo?"), .stalled("Pregunta si confiás en la carpeta")] {
            var night = Night([.claude, .claude])
            night.start(0)
            night.sights[night.ids[0]] = sight
            let orders = night.run()
            #expect(night.shift.errands[0].needsYou)
            // Nunca se le escribe ni se la cierra.
            #expect(orders == [.prepare(night.ids[1])])
            night.start(1)
            night.sights[night.ids[1]] = .finished(question: nil)
            night.run()
            #expect(!night.shift.isOn)
            #expect(night.shift.errands[0].needsYou)
            // A la mañana le contestás y termina.
            night.sights[night.ids[0]] = .working
            night.run()
            night.sights[night.ids[0]] = .finished(question: nil)
            night.run()
            #expect(night.phases == [.done, .done])
        }
    }

    @Test func atTheLimitTheTaskWaitsAndTheRestWaitToo() {
        var night = Night([.claude, .claude])
        night.start(0)
        let release = night.now + 3600
        night.sights[night.ids[0]] = .paused(until: release)
        #expect(night.run(600).isEmpty)
        #expect(night.phases == [.paused, .waiting])
        #expect(night.shift.hold == .limit(until: release))
        // Se liberó: la que estaba en pausa sigue primero, y la otra no se le adelanta.
        night.sleep(3000)
        night.run(5)
        #expect(night.phases == [.paused, .waiting])
        night.sights[night.ids[0]] = .working
        night.run()
        #expect(night.phases == [.working, .waiting])
        #expect(night.launches == [1, 0])
    }

    @Test func atTheLimitTheRestGoWithTheOtherOneIfYouSaidSo() {
        var night = Night([.claude, .claude])
        night.shift.settings.switchesAgent = true
        night.shift.errands[1].start.model = "opus"
        night.shift.errands[1].start.permissions = .auto
        night.start(0)
        night.sights[night.ids[0]] = .paused(until: night.now + 3600)
        #expect(night.run() == [.prepare(night.ids[1])])
        let moved = night.shift.errands[1]
        #expect(moved.kind == .codex)
        #expect(moved.start.prompt == "Tarea 2")
        #expect(moved.start.permissions == .auto)
        // Los modelos son de cada una.
        #expect(moved.start.model == nil)
    }

    @Test func writesToTheOneThatDoesNotGoOnByItself() {
        var night = Night([.claude])
        night.start(0)
        night.sights[night.ids[0]] = .paused(until: night.now + 100)
        night.run()
        night.sights[night.ids[0]] = .released
        #expect(night.run() == [.nudge(night.ids[0])])
        // Mientras le llega no se le escribe de nuevo.
        #expect(night.run(30).isEmpty)
        night.sights[night.ids[0]] = .working
        night.run()
        night.sights[night.ids[0]] = .finished(question: nil)
        night.run()
        #expect(night.phases == [.done])
    }

    @Test func aReleasedOneThatNeverAnswersIsLeftForYou() {
        var night = Night([.claude, .codex])
        night.start(0)
        night.sights[night.ids[0]] = .released
        night.run(3600)
        #expect(night.log.count { $0 == .nudge(night.ids[0]) } == Errand.maxReleases)
        #expect(night.phases[0] == .question)
        #expect(night.phases[1] != .waiting)
    }

    @Test func doesNotStartMoreNearTheWeeklyLimit() {
        var night = Night([.claude, .claude])
        night.start(0)
        night.budgets[.claude] = .init(weekly: 80)
        night.run()
        // La que está en curso termina.
        #expect(night.phases == [.working, .waiting])
        night.sights[night.ids[0]] = .finished(question: nil)
        #expect(night.run() == [.ended])
        #expect(night.phases == [.done, .waiting])
        #expect(night.shift.ending == .weeklyCap)
        #expect(night.shift.weeklyBefore[.claude] == 10 && night.shift.weeklyNow[.claude] == 80)
    }

    @Test func theWeeklyLimitOfOneDoesNotStopTheOther() {
        var night = Night([.claude, .codex])
        night.budgets[.claude] = .init(weekly: 95)
        #expect(night.run() == [.prepare(night.ids[1])])
    }

    @Test func anEndlessTaskIsStoppedAndNothingIsLost() {
        var night = Night([.claude, .claude])
        night.shift.settings.maxHours = 1
        night.start(0)
        night.run(3600)
        #expect(night.log.last == .interrupt(night.ids[0]))
        #expect(night.phases == [.stopping, .waiting])
        // No frenó con Esc: se cierra, y recién ahí empieza la otra.
        let orders = night.run(Errand.stopGrace.rounded().asInt)
        #expect(orders == [.stop(night.ids[0]), .prepare(night.ids[1])])
        #expect(night.phases[0] == .tooLong)
    }

    @Test func oneThatStopsWithEscapeIsNotClosed() {
        var night = Night([.claude])
        night.shift.settings.maxHours = 1
        night.start(0)
        night.run(3600)
        night.sights[night.ids[0]] = .finished(question: nil)
        #expect(night.run() == [.ended])
        #expect(night.phases == [.tooLong])
    }

    @Test func sleepingDoesNotCountAsWork() {
        var night = Night([.claude])
        night.start(0)
        for _ in 0..<5 {
            night.sleep(3600)
            night.run()
        }
        #expect(night.phases == [.working])
        #expect(night.shift.errands[0].worked < 60)
    }

    @Test func onBatteryItStartsNothingUntilYouPlugItIn() {
        var night = Night([.claude])
        night.isPlugged = false
        #expect(night.run(60).isEmpty)
        #expect(night.shift.hold == .battery && night.shift.isOn)
        night.isPlugged = true
        #expect(night.run() == [.prepare(night.ids[0])])
        // Si la desenchufás con una en curso, esa sigue.
        night.isPlugged = false
        night.start(0)
        #expect(night.phases == [.working])
    }

    @Test func aPassingErrorIsRetriedTwiceAndOthersAreNot() {
        var night = Night([.claude, .codex])
        night.start(0)
        night.sights[night.ids[0]] = .failed("Saturado", passing: true)
        night.run(299)
        #expect(!night.log.contains(.nudge(night.ids[0])))
        night.run(5)
        #expect(night.log.contains(.nudge(night.ids[0])))
        night.run(3600)
        #expect(night.log.count { $0 == .nudge(night.ids[0]) } == 2)
        #expect(night.phases[0] == .failed && night.shift.errands[0].note == "Saturado")
        #expect(night.phases[1] != .waiting)

        night = Night([.claude])
        night.start(0)
        night.sights[night.ids[0]] = .failed("Iniciá sesión", passing: false)
        #expect(night.run() == [.ended])
        #expect(night.phases == [.failed])
    }

    @Test func oneThatClosesIsReopenedOnce() {
        var night = Night([.claude])
        night.start(0)
        night.sights[night.ids[0]] = .closed
        #expect(night.run() == [.reopen(night.ids[0])])
        night.sights[night.ids[0]] = nil
        night.run(10)
        night.sights[night.ids[0]] = .working
        night.run()
        night.sights[night.ids[0]] = .closed
        #expect(night.run() == [.ended])
        #expect(night.phases == [.question])
    }

    @Test func aBranchThatCannotBeCreatedDoesNotStopTheNight() {
        var night = Night([.claude, .claude])
        night.run()
        night.sights[night.ids[0]] = .broken("La rama ya existe")
        #expect(night.run() == [.prepare(night.ids[1])])
        #expect(night.shift.errands[0].phase == .failed && night.shift.errands[0].note == "La rama ya existe")
    }

    @Test func pausingLetsTheCurrentOneFinish() {
        var night = Night([.claude, .claude])
        night.start(0)
        night.shift.pause(now: night.now)
        night.run(10)
        night.sights[night.ids[0]] = .finished(question: nil)
        #expect(night.run(10).isEmpty)
        #expect(night.phases == [.done, .waiting])
        // Al seguir, no repite la que ya está.
        night.shift.begin(now: night.now)
        #expect(night.run() == [.prepare(night.ids[1])])
    }

    @Test func afterACrashItNeverRepeatsAPrompt() throws {
        // Se guarda y se vuelve a leer en cada momento posible.
        for moment in 0..<4 {
            var night = Night([.claude, .codex])
            night.run()
            night.shift.change(night.ids[0]) { $0.named("noche-tarea-1") }
            if moment >= 2 {
                night.sights[night.ids[0]] = .ready
                night.run()
            }
            if moment >= 3 {
                night.shift.change(night.ids[0]) { $0.opened(session: UUID()) }
                night.sights[night.ids[0]] = .working
                night.run()
            }
            night.shift = try JSONDecoder().decode(NightShift.self, from: JSONEncoder().encode(night.shift))
            // En el primero, la rama no llegó a crearse.
            night.shift.change(night.ids[0]) { $0.recover(branchExists: moment > 0) }
            #expect(night.shift.isOn)
            #expect(night.phases[0] == [.waiting, .preparing, .preparing, .working][moment])
            night.sights = [:]
            let orders = night.run()
            #expect(orders == (moment == 0 ? [.prepare(night.ids[0])] : []))
            #expect(night.phases[1] == .waiting)
        }
    }

    @Test func beingQuietIsNotBeingDone() {
        var night = Night([.claude, .claude])
        night.start(0)
        // Al despertar la Mac está quieta, y la noche entera durmiendo no cuenta como silencio.
        night.sights[night.ids[0]] = .quiet
        for _ in 0..<5 {
            night.sleep(3600)
            night.run()
        }
        #expect(night.phases == [.working, .waiting])
        night.sights[night.ids[0]] = .working
        night.run()
        night.sights[night.ids[0]] = .quiet
        #expect(night.run(599).isEmpty && night.phases == [.working, .waiting])
        // Si de verdad no sigue, queda para vos y no como lista.
        #expect(night.run(2) == [.prepare(night.ids[1])] && night.phases[0] == .question)
        night.sights[night.ids[0]] = .finished(question: nil)
        night.run()
        #expect(night.phases[0] == .done)
    }

    @Test func aBranchThatNeverGetsReadyDoesNotHoldTheNight() {
        var night = Night([.claude, .claude])
        night.run()
        night.sights[night.ids[0]] = .quiet
        night.run(1790)
        #expect(night.phases == [.preparing, .waiting])
        night.run(20)
        #expect(night.phases[0] == .failed && night.log.last == .prepare(night.ids[1]))
    }

    @Test func oneYouStoppedIsNotDone() {
        var night = Night([.claude, .claude])
        night.start(0)
        night.sights[night.ids[0]] = .interrupted
        #expect(night.run() == [.prepare(night.ids[1])] && night.shift.errands[0].needsYou)
        night.run(5)
        #expect(night.shift.errands[0].note == "La frenaste")
    }

    @Test func aLimitWithNoReleaseTimeIsWaitedForUntilTheMorning() {
        var night = Night([.claude, .claude])
        night.start(0)
        night.sights[night.ids[0]] = .paused(until: nil)
        #expect(night.run(60).isEmpty && night.shift.isOn && night.shift.hold == .limit(until: nil))
        let release = night.now + 1800
        night.sights[night.ids[0]] = .paused(until: release)
        night.run()
        #expect(night.shift.hold == .limit(until: release))
        night.sights[night.ids[0]] = .paused(until: nil)
        night.sleep(12 * 3600)
        #expect(night.run() == [.ended] && night.shift.ending == .limit)
    }

    @Test func aLimitThatLastsDaysEndsTheNight() {
        var night = Night([.claude, .claude])
        night.start(0)
        night.sights[night.ids[0]] = .paused(until: night.now + 3 * 24 * 3600)
        #expect(night.run() == [.ended] && night.phases == [.paused, .waiting])
    }

    @Test func oneThatWasCutIsReopenedAtItsTimeAndNotBefore() throws {
        var night = Night([.claude])
        night.start(0)
        night.sights[night.ids[0]] = .failed("Saturado", passing: true)
        night.run()
        night.sights[night.ids[0]] = .closed
        #expect(night.run(290).isEmpty && night.phases == [.retrying])
        // Que quedó a medias no se olvida aunque Havebee se cierre.
        night.shift = try JSONDecoder().decode(NightShift.self, from: JSONEncoder().encode(night.shift))
        while !night.log.contains(.reopen(night.ids[0])), night.phases == [.retrying] { night.run() }
        #expect(night.log.last == .reopen(night.ids[0]) && night.shift.errands[0].wasCut)
        night.sights[night.ids[0]] = .working
        night.run()
        #expect(!night.shift.errands[0].wasCut)
    }

    @Test func oneItCouldNotWriteToIsLeftForYouAtOnce() {
        var night = Night([.claude])
        night.start(0)
        night.sights[night.ids[0]] = .paused(until: night.now + 1)
        night.run()
        night.sights[night.ids[0]] = .released
        night.run(2)
        #expect(night.log.last == .nudge(night.ids[0]))
        night.sights[night.ids[0]] = .stalled("Hay algo a medio escribir")
        night.run()
        #expect(night.phases == [.question] && night.shift.errands[0].note == "Hay algo a medio escribir")
    }

    @Test func aReleasedOneWaitsForTheOneThatIsWorking() {
        var night = Night([.claude, .codex, .codex])
        night.start(0)
        night.sights[night.ids[0]] = .paused(until: nil)
        night.shift.change(night.ids[1]) { $0.kind = .codex }
        night.run()
        #expect(night.phases == [.paused, .preparing, .waiting])
        night.start(1)
        night.sights[night.ids[0]] = .paused(until: night.now + 1)
        night.run()
        night.sights[night.ids[0]] = .released
        night.run(30)
        #expect(night.phases == [.paused, .working, .waiting] && !night.log.contains(.nudge(night.ids[0])))
        // Termina la otra: sigue la que se había frenado, antes que una nueva.
        night.sights[night.ids[1]] = .finished(question: nil)
        #expect(night.run(2) == [.nudge(night.ids[0])] && night.phases == [.working, .done, .waiting])
    }

    @Test func pausedItDoesNotStopTheOneThatKeepsWorking() {
        var night = Night([.claude])
        night.shift.settings.maxHours = 1
        night.start(0)
        night.shift.pause(now: night.now)
        night.run(4000)
        #expect(night.phases == [.working] && !night.log.contains(.interrupt(night.ids[0])))
    }

    @Test func aBrokenEntryDoesNotTakeTheOthersWithIt() throws {
        let night = Night([.claude, .codex])
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(night.shift)) as? [String: Any])
        var errands = try #require(json["errands"] as? [[String: Any]])
        errands[0]["kind"] = "marciano"
        errands[1]["phase"] = "bailando"
        json["errands"] = errands
        let read = try JSONDecoder().decode(NightShift.self, from: JSONSerialization.data(withJSONObject: json))
        // Una fase que no se conoce nunca vuelve a empezar sola.
        #expect(read.errands.map(\.phase) == [.failed])
    }

    @Test func readsHowMuchIsLeftFromTheAccount() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func usage(_ limits: [UsageLimit]) -> UsageSnapshot {
            UsageSnapshot(agent: .claude, contextPercent: nil, limits: limits, updatedAt: now)
        }
        let fine = NightShift.Budget(usage([.init(windowMinutes: 300, usedPercent: 40, resetsAt: now + 60),
                                            .init(windowMinutes: 10080, usedPercent: 71, resetsAt: now + 9000)]), now: now)
        #expect(fine == .init(weekly: 71))
        let full = NightShift.Budget(usage([.init(windowMinutes: 300, usedPercent: 100, resetsAt: now + 60)]), now: now)
        #expect(full == .init(blockedUntil: now + 60))
        #expect(NightShift.Budget(nil, now: now) == .init())
    }

    @Test(arguments: [("Listo.\n\n¿Lo subo?", "¿Lo subo?"), ("¿Por qué fallaba? Por el índice.", nil), ("**¿Querés que siga?**", "¿Querés que siga?"),
                      ("- Want me to push it?\n\n---\n", "Want me to push it?"), ("Listo, pasan las 12 pruebas.", nil), ("", nil),
                      ("Elegí una (¿A o B?)", "Elegí una (¿A o B?)"),
                      ("Hay dos maneras. ¿Cuál preferís?\n\n1. Con caché\n2. Sin caché", "Hay dos maneras. ¿Cuál preferís?"),
                      ("Which one?\n- **A)** fast\n- **B)** safe\n\nLet me know.", "Which one?"),
                      ("¿Lo subo? Avisame.", "¿Lo subo?"), ("¿Lo subo?\n\nQuedo atento.", "¿Lo subo?"),
                      ("## ¿Qué cambié?\n- El carrito\n- El buscador", nil), ("**¿Qué cambié?**\n- El carrito\n- El buscador", nil),
                      ("Listo. Avisame si querés que lo suba.", nil), ("Cambié:\n- El carrito\n- El buscador", nil), ("Avisame.", nil)])
    func tellsAQuestionFromAnAnswer(_ answer: String, _ question: String?) {
        #expect(AnswerQuestion.last(in: answer) == question)
    }
}

private extension TimeInterval {
    var asInt: Int { Int(self) }
}
