import Foundation

/// Si la respuesta de un agente termina preguntándote algo.
public enum AnswerQuestion {
    /// Mira la última línea con texto: «¿Lo subo?» sí; una pregunta en el medio, ya contestada, no.
    public static func asks(_ answer: String) -> Bool {
        let lines = answer.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = lines.last(where: { $0.contains(where: \.isLetter) }) else { return false }
        // «**¿Lo subo?**», «(¿lo subo?)»: lo que cierra no es parte de la pregunta.
        let end = last.last { $0.isLetter || $0.isNumber || "?.!:".contains($0) }
        return end == "?"
    }
}
