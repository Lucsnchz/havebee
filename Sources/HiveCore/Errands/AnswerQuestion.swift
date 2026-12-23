import Foundation

/// Si la respuesta de un agente termina preguntándote algo, y qué.
public enum AnswerQuestion {
    static let maxLength = 300

    /// Mira la última línea con texto: «¿Lo subo?» sí; una pregunta en el medio, ya contestada, no. Tampoco la tapan un
    /// «Avisame.» ni las opciones entre las que hay que elegir.
    public static func last(in answer: String) -> String? {
        var lines = answer.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains(where: \.isLetter) }
        if let line = lines.last, let closing = line.firstMatch(of: closing) {
            let before = line[..<closing.range.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " *_)»\""))
            if before.isEmpty { lines.removeLast() } else if before.hasSuffix("?") { lines[lines.count - 1] = before }
        }
        if let line = lines.last, question(in: line) == nil {
            let options = lines.reversed().prefix { $0.prefixMatch(of: option) != nil }.count
            // «## ¿Qué cambié?» y una lista es un título, no una pregunta.
            if options > 1, let asking = lines.dropLast(options).last, !asking.hasPrefix("#"), !asking.hasSuffix("**") { return question(in: asking) }
        }
        return lines.last.flatMap(question)
    }

    private nonisolated(unsafe) static let closing = /(?i)\b(avisame|decime|contame|confirmame|quedo atento|quedo a la espera|let me know|tell me)\b[^?]*$/
    private nonisolated(unsafe) static let option = /([-*•]|\**(\d{1,2}|[A-Za-z])[.)])\s/

    private static func question(in last: String) -> String? {
        // «**¿Lo subo?**», «(¿lo subo?)»: lo que cierra no es parte de la pregunta.
        let end = last.last { $0.isLetter || $0.isNumber || "?.!:".contains($0) }
        guard end == "?" else { return nil }
        let text = last.trimmingCharacters(in: CharacterSet(charactersIn: "*_`#>- "))
        // Lo que importa está al final.
        return text.count > maxLength ? "…" + text.suffix(maxLength) : text
    }
}
