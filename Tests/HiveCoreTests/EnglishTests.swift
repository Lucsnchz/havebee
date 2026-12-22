import Foundation
import Testing
@testable import HiveCore

/// El inglés sale del catálogo. Que no falte ninguno lo revisa `scripts/textos.sh --check`; acá va lo que tiene que
/// coincidir con el código.
@Suite("Los textos en inglés que Havebee vuelve a leer")
struct EnglishTests {
    func english(_ key: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let catalog = try #require(JSONValue.parse(Data(contentsOf: root.appendingPathComponent("Resources/Localizable.xcstrings"))))
        return try #require(catalog["strings"]?[key]?["localizations"]?["en"]?["stringUnit"]?["value"]?.string)
    }

    @Test("El mensaje con el que retoma una tarea se reconoce también en inglés: no pasa por uno tuyo")
    func prompt() throws {
        let prompt = try english(InterruptedWork.prompt)
        #expect(prompt != InterruptedWork.prompt && InterruptedWork.isPrompt(prompt))
    }

    @Test("Rechazar un permiso le llega a Claude en inglés con el apóstrofo de «Don't»")
    func denial() throws {
        let denial = try english(PermissionBridge.denial)
        #expect(denial.contains("Don't") && PermissionBridge.denied(denial).contains(#"Don'\''t"#))
    }
}
