import Foundation
@testable import HiveCore
import Testing

@Suite("Carrera: las reglas")
struct RaceTests {
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var sights: [UUID: ErrandSight] = [:]

    private func race(_ kinds: [SessionKind] = [.claude, .codex], command: String? = nil) -> Race {
        Race(projectId: UUID(), prompt: "Arreglá el buscador", runners: kinds.map { ($0, nil) }, permissions: .auto, command: command)
    }

    private mutating func step(_ race: inout Race, _ seconds: Int = 1) -> [ErrandOrder] {
        var orders: [ErrandOrder] = []
        for _ in 0..<seconds {
            now += 1
            orders += race.step(now: now, sights: sights)
        }
        return orders
    }

    /// Todas trabajando.
    private mutating func running(_ race: inout Race) {
        race.starts(from: "abc")
        for errand in race.entries {
            _ = step(&race)
            sights[errand.id] = .ready
            _ = step(&race)
            race.change(errand.id) { $0.opened(session: UUID(), baseCommit: "abc") }
            sights[errand.id] = .working
            _ = step(&race)
        }
    }

    @Test mutating func allStartFromTheSameCommitAndWorkAtTheSameTime() {
        var race = race([.claude, .codex, .grok])
        let ids = race.entries.map(\.id)
        #expect(step(&race, 5).isEmpty)
        race.starts(from: "abc")
        #expect(race.entries.map(\.base) == ["abc", "abc", "abc"])
        // Las copias, de a una.
        #expect(step(&race, 3) == [.prepare(ids[0])])
        sights[ids[0]] = .ready
        #expect(step(&race) == [.launch(ids[0]), .prepare(ids[1])])
        sights[ids[0]] = .working
        sights[ids[1]] = .ready
        #expect(step(&race) == [.launch(ids[1]), .prepare(ids[2])])
        sights[ids[1]] = .working
        sights[ids[2]] = .ready
        #expect(step(&race) == [.launch(ids[2])])
        sights[ids[2]] = .working
        #expect(step(&race, 10).isEmpty)
        #expect(race.entries.allSatisfy { $0.phase == .working })
        #expect(race.entries.map(\.worked) == [12, 11, 10])
    }

    @Test mutating func checksOneAtATimeOnceNobodyIsWorking() {
        var race = race([.claude, .codex, .grok], command: "  npm test ")
        #expect(race.command == "npm test")
        running(&race)
        let ids = race.entries.map(\.id)
        sights[ids[0]] = .finished(question: nil)
        #expect(step(&race, 5).isEmpty)
        sights[ids[1]] = .failed("No se conectó", passing: true)
        sights[ids[2]] = .finished(question: nil)
        #expect(step(&race, 5) == [.check(ids[0])])
        #expect(race.isRunning)
        race.checked(ids[0], .passed)
        #expect(step(&race, 5) == [.check(ids[2])])
        race.checked(ids[2], .failed)
        #expect(step(&race, 5) == [.ended])
        // La que no terminó no se comprueba.
        #expect(race.checks == [ids[0]: .passed, ids[2]: .failed] && !race.isRunning)
        race.recheck(ids[2])
        #expect(step(&race, 5) == [.check(ids[2])])
        race.checked(ids[2], .passed)
        #expect(step(&race, 5).isEmpty)
    }

    @Test mutating func doesNothingOnItsOwnWhenOneStops() {
        var race = race()
        running(&race)
        let ids = race.entries.map(\.id)
        sights[ids[0]] = .paused(until: now + 60)
        sights[ids[1]] = .closed
        #expect(step(&race, 5).isEmpty)
        #expect(race.entries.map(\.phase) == [.paused, .question])
        sights[ids[0]] = .released
        #expect(step(&race, 5) == [.ended])
        #expect(race.entries[0].phase == .question)
        // Le escribís y sigue, también si no había terminado.
        sights[ids[0]] = .failed("Se cortó", passing: false)
        _ = step(&race)
        #expect(race.entries[0].phase == .failed)
        sights[ids[0]] = .working
        _ = step(&race)
        #expect(race.entries[0].phase == .working)
        sights[ids[0]] = .finished(question: nil)
        #expect(step(&race, 5).isEmpty && race.entries[0].phase == .done)
    }

    @Test mutating func choosingStopsTheOthersAndIsKept() throws {
        var race = race([.claude, .codex, .grok], command: "npm test")
        race.starts(from: "abc")
        _ = step(&race)
        sights[race.entries[0].id] = .ready
        _ = step(&race)
        race.choose(race.entries[0].id)
        #expect(race.entries.map(\.phase) == [.launching, .failed, .failed] && race.others.count == 2)
        #expect(step(&race, 5).isEmpty)
        let saved = try JSONDecoder().decode([Lossy<Race>].self, from: Data("[{\"id\":3},".utf8) + JSONEncoder().encode(race) + Data("]".utf8))
        #expect(saved.map { $0.value == nil } == [true, false])
        #expect(saved[1].value?.chosen == race.chosen && saved[1].value?.entries.map(\.phase) == race.entries.map(\.phase))
    }
}
