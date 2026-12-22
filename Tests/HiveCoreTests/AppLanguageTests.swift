import Foundation
import Testing
@testable import HiveCore

@Suite("Idioma de la app")
struct AppLanguageTests {
    @Test("Se ve en español o en inglés según lo que eligió macOS, y sin traducciones en español")
    func shown() {
        #expect(AppLanguage.shown(localizations: ["en", "es"], preferred: ["es"]) == .spanish)
        #expect(AppLanguage.shown(localizations: ["en", "es"], preferred: ["en"]) == .english)
        #expect(AppLanguage.shown(localizations: [], preferred: ["en"]) == .spanish)
        #expect(AppLanguage.current == .spanish)
    }

    @Test("Elegir un idioma queda guardado para esta app, y «Como la Mac» lo borra")
    func choose() throws {
        let domain = "hive-idioma-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: domain))
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        // La lista de la Mac se ve desde cualquier app, pero no cuenta como elegida.
        #expect(AppLanguage.chosen(defaults, domain: domain) == .system)
        for language in [AppLanguage.english, .spanish] {
            language.choose(defaults)
            #expect(AppLanguage.chosen(defaults, domain: domain) == language)
        }
        // Lo que escribe Ajustes del Sistema lleva el país.
        defaults.set(["es-AR", "en-US"], forKey: AppLanguage.key)
        #expect(AppLanguage.chosen(defaults, domain: domain) == .spanish)
        AppLanguage.system.choose(defaults)
        #expect(AppLanguage.chosen(defaults, domain: domain) == .system)
    }

    @Test("Las fechas van en el idioma de la app: en español siempre igual, en inglés con las costumbres del país")
    func locale() {
        #expect(AppLanguage.locale(for: .spanish, system: Locale(identifier: "es_AR")).identifier == "es")
        #expect(AppLanguage.locale(for: .english, system: Locale(identifier: "de_DE")).identifier == "en")
        #expect(AppLanguage.locale(for: .english, system: Locale(identifier: "en_GB")).identifier == "en_GB")
    }
}
