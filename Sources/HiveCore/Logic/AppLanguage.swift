import Foundation

/// En qué idioma habla Havebee. En el código cada texto va en español y es la clave de su traducción, que está en
/// `Resources/Localizable.xcstrings`. macOS elige según el idioma de la Mac: español, o inglés para todos los demás.
public enum AppLanguage: String, CaseIterable, Sendable, Identifiable {
    /// El que diga la Mac.
    case system
    case spanish = "es"
    case english = "en"

    public var id: Self { self }

    /// Donde macOS busca el idioma que elegiste para una app (también lo escribe Ajustes del Sistema).
    static let key = "AppleLanguages"

    /// Lo elegido para esta app, no lo que manda la Mac. `domain`: el identificador de la app.
    public static func chosen(_ defaults: UserDefaults = .standard, domain: String) -> AppLanguage {
        guard let first = (defaults.persistentDomain(forName: domain)?[key] as? [String])?.first else { return .system }
        return Locale.Language(identifier: first).languageCode == .spanish ? .spanish : .english
    }

    /// Vale desde la próxima vez que se abre.
    public func choose(_ defaults: UserDefaults = .standard) {
        if self == .system { defaults.removeObject(forKey: Self.key) } else { defaults.set([rawValue], forKey: Self.key) }
    }

    /// El que se está viendo. Sin traducciones a mano (`swift run`, los tests), español.
    public static let current: AppLanguage = shown(localizations: Bundle.main.localizations, preferred: Bundle.main.preferredLocalizations)

    static func shown(localizations: [String], preferred: [String]) -> AppLanguage {
        localizations.contains(english.rawValue) && preferred.first == english.rawValue ? .english : .spanish
    }

    /// Para escribir fechas y horas en el idioma de la app. En español, siempre «13:43»: «1:43 p. m.» quedaba con dos
    /// puntos al final de una oración. En inglés, con las costumbres del país si también habla inglés.
    public static let locale: Locale = locale(for: current, system: .current)

    static func locale(for language: AppLanguage, system: Locale) -> Locale {
        language == .english && system.language.languageCode == .english ? system : Locale(identifier: language.rawValue)
    }
}
