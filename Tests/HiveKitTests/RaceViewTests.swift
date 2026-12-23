import AppKit
import Foundation
@testable import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
@Suite("Carreras: la pantalla")
struct RaceViewTests {
    private func render(_ view: some View, _ w: RaceWorld, _ size: CGSize, _ name: String, settle: TimeInterval = 0.4) async {
        let reps = await Snapshot.render(view.environment(w.store), size: size, name: name, defaults: w.world.defaults, settle: settle)
        for rep in reps { #expect(Snapshot.distinctColors(rep) > 6) }
    }

    private func change(_ w: RaceWorld, _ index: Int, _ files: [String: String]) throws {
        for (path, text) in files {
            let url = URL(fileURLWithPath: try w.folder(index)).appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    @Test("Mientras corren, al comparar y después de elegir")
    func wholeRace() async throws {
        let w = try await RaceWorld(command: "npm test")
        try await w.start()
        await render(HomeView(), w, CGSize(width: 1200, height: 460), "carrera-1-inicio")
        let search = ["import { index } from './index'", "", "export function search(text) {", "  const words = text.toLowerCase().trim().split(' ')",
                      "  return index.filter((item) => words.every((word) => item.name.includes(word)))", "}"]
        try change(w, 0, ["src/search.js": search.joined(separator: "\n") + "\n", "src/index.js": "export const index = []\n", "tests/search.test.js": "test('busca', () => {})\n"])
        try change(w, 1, ["src/search.js": (search.prefix(3) + ["  return index.filter((item) => item.name === text)", "}"]).joined(separator: "\n") + "\n"])
        try w.finish(0)
        w.tick(400)
        await render(RaceSheet(target: .race(w.race.id)), w, CGSize(width: 1180, height: 740), "carrera-2-una-sigue", settle: 1.5)
        try w.finish(1)
        for (index, code) in [Int32(0), 1].enumerated() {
            let run = try #require(w.store.checkRun(of: w.race.entries[index]))
            run.running = false
            run.exitCode = code
            w.tick(2)
        }
        await render(RaceSheet(target: .race(w.race.id)), w, CGSize(width: 1180, height: 740), "carrera-3-comparar", settle: 1.5)
        #expect(await waitUntil { w.race.entries.allSatisfy { $0.changes != nil } })
        await render(HomeView(), w, CGSize(width: 1200, height: 460), "carrera-4-inicio-lista")
        w.store.chooseInRace(w.race, w.race.entries[0])
        await render(HomeView(), w, CGSize(width: 1200, height: 460), "carrera-5-inicio-elegida")
    }

    @Test("Armar una: arranca con dos IAs distintas")
    func form() async throws {
        let w = try await RaceWorld()
        await render(RaceSheet(target: .new), w, CGSize(width: 560, height: 700), "carrera-0-nueva", settle: 1)
    }
}
