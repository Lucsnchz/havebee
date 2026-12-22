import Foundation

/// Las respuestas que usás seguido, para no volver a escribirlas.
public struct SavedReplies: Equatable, Sendable {
    /// Con las que arranca; se pueden borrar.
    public static let starters = [
        String(localized: "Dale, seguí."),
        String(localized: "Corré los tests y corregí lo que falle."),
        String(localized: "Antes de seguir, mostrame qué cambiaste."),
        String(localized: "Hacé un commit con esto."),
    ]

    public private(set) var items: [String]

    /// `saved`: lo que quedó en los ajustes; nil si nunca tocaste la lista. Vacía es que las borraste todas.
    public init(saved: [String]?) { items = saved ?? Self.starters }

    /// Si vale la pena guardarla: no está vacía ni repetida.
    public func canAdd(_ text: String) -> Bool {
        let text = Self.clean(text)
        return !text.isEmpty && !items.contains { $0.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    /// La nueva va primera, que es donde la vas a buscar.
    public mutating func add(_ text: String) {
        if canAdd(text) { items.insert(Self.clean(text), at: 0) }
    }

    public mutating func remove(_ text: String) { items.removeAll { $0 == text } }

    /// Al elegir una con algo ya escrito, va abajo: lo tuyo no se pierde.
    public static func insert(_ reply: String, into text: String) -> String {
        let text = clean(text)
        return text.isEmpty ? reply : text + "\n" + reply
    }

    private static func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
