import AppKit
import SwiftUI
import Testing
@testable import HiveKit

@MainActor
@Suite("La letra")
struct TypographyTests {
    private static func size(_ text: String, _ font: Font) -> CGSize {
        NSHostingView(rootView: Text(text).font(font).fixedSize()).fittingSize
    }

    @Test("Las iniciales entran en los íconos chicos sin bajar de 11 puntos", arguments: [CGFloat(16), 18, 20, 22])
    func initialsFit(tile: CGFloat) {
        // Las más anchas que hay, y otras comunes.
        for initials in ["WW", "MW", "EC", "TI"] {
            let drawn = Self.size(initials, HiveFont.glyph(initials, in: tile))
            #expect(drawn.width <= tile, "\(initials) en \(tile): \(drawn.width)")
            #expect(drawn.height == Self.size(initials, HiveFont.meta).height, "\(initials) en \(tile): \(drawn.height)")
        }
    }

    @Test("En los íconos grandes las iniciales crecen con el ícono")
    func initialsGrow() {
        let rail = Self.size("EC", HiveFont.glyph("EC", in: 40)), header = Self.size("EC", HiveFont.glyph("EC", in: 56))
        #expect(rail.height > Self.size("EC", HiveFont.body).height && header.height > rail.height)
    }
}
