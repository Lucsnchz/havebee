import Foundation

/// Si la respuesta de un agente termina preguntándote algo, y qué.
public enum AnswerQuestion {
    static let maxLength = 300

    /// Mira la última línea con texto: «¿Lo subo?» sí; una pregunta en el medio, ya contestada, no.
    public static func last(in answer: String) -> String? {
        let lines = answer.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = lines.last(where: { $0.contains(where: \.isLetter) }) else { return nil }
        // «**¿Lo subo?**», «(¿lo subo?)»: lo que cierra no es parte de la pregunta.
        let end = last.last { $0.isLetter || $0.isNumber || "?.!:".contains($0) }
        guard end == "?" else { return nil }
        let text = last.trimmingCharacters(in: CharacterSet(charactersIn: "*_`#>- "))
        // Lo que importa está al final.
        return text.count > maxLength ? "…" + text.suffix(maxLength) : text
    }
}
