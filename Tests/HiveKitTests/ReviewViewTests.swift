import AppKit
@testable import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
@Suite("Revisión entre IAs: la pantalla")
struct ReviewViewTests {
    private func render(_ view: some View, _ w: ReviewWorld, _ size: CGSize, _ name: String) async {
        for rep in await Snapshot.render(view.environment(w.store), size: size, name: name, defaults: w.world.defaults) { #expect(Snapshot.distinctColors(rep) > 6) }
    }

    @Test("La franja de la sesión en cada estado, la tarjeta y el ajuste del proyecto")
    func states() async throws {
        let w = try await ReviewWorld()
        try await w.workUntilReview(answer: "Hice la mitad. ¿Sigo con la otra?")
        let id = w.author
        let reading = try #require(w.review)
        func over(_ result: ReviewResult) -> Review {
            var review = reading
            _ = review.end(result)
            return review
        }
        var fixing = reading
        _ = fixing.step(now: w.world.now, reader: .answered("x\nHALLAZGOS: 2"), author: .free, isAlone: false)
        let all = [reading, fixing, over(.init(.clean, by: .codex)), over(.init(.handled, by: .codex, found: 2)), over(.init(.yours, by: .codex, found: 1)),
                   over(.init(.failed, by: .codex, note: "llegó a su límite de uso"))]
        // Una debajo de la otra, cada una con su sesión.
        let branch = try #require(w.store.project(w.project)?.branches.first)
        let ids = all.map { review in
            let id = w.store.addSession(to: branch.id, kind: .claude, start: nil)!.id
            w.store.reviews[id] = review
            return id
        }
        await render(VStack(spacing: 6) { ForEach(ids, id: \.self) { ReviewBar(sessionId: $0, kind: .claude) } }.padding(), w, CGSize(width: 760, height: 330), "revision-1-franja")
        for id in ids { #expect(await w.store.performRemove(.session(id))) }
        w.store.reviews[id] = over(.init(.yours, by: .codex, found: 2))
        await render(HomeView(), w, CGSize(width: 1200, height: 420), "revision-2-inicio")
        await render(ProjectDetailView(projectId: w.project), w, CGSize(width: 900, height: 760), "revision-3-proyecto")
    }
}
