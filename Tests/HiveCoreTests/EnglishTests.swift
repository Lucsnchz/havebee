import Foundation
import Testing
@testable import HiveCore

/// El inglés sale del catálogo. Que no falte ninguno lo revisa `scripts/textos.sh --check`; acá va lo que tiene que
/// coincidir con el código.
@Suite("Los dos idiomas de la app")
struct EnglishTests {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func english(_ key: String) throws -> String {
        let catalog = try #require(JSONValue.parse(Data(contentsOf: root.appendingPathComponent("Resources/Localizable.xcstrings"))))
        return try #require(catalog["strings"]?[key]?["localizations"]?["en"]?["stringUnit"]?["value"]?.string)
    }

    @Test("La app lleva cada texto también en español: el que falta en su carpeta, macOS lo muestra en inglés")
    func bothLanguages() throws {
        let out = TempDir()
        let result = ProcessCommandRunner().run(root.path + "/scripts/compilar-textos.sh", [out.url.path], cwd: root.path)
        #expect(result.ok, "\(result.stderr)")
        func texts(_ language: String) throws -> [String: String] {
            let file = try Data(contentsOf: out.url.appendingPathComponent("\(language).lproj/Localizable.strings"))
            return try #require(PropertyListSerialization.propertyList(from: file, format: nil) as? [String: String])
        }
        let spanish = try texts("es"), english = try texts("en")
        #expect(english["Ajustes"] == "Settings" && spanish["Ajustes"] == "Ajustes")
        #expect(english.count > 1700 && Set(english.keys).subtracting(spanish.keys).isEmpty)
        #expect(spanish.allSatisfy { $0.key == $0.value })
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
