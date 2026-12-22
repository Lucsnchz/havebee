import Foundation

/// Un comentario sobre una línea o un rango de un diff. Guarda las líneas como se veían al escribirlo: si el
/// archivo cambia después, sigue diciendo de qué hablabas.
public struct DiffComment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let path: String
    /// Es de la parte preparada del archivo, que tiene su propio diff.
    public let staged: Bool
    public let lines: [DiffLine]
    public var note: String

    public init(id: UUID = UUID(), path: String, staged: Bool, lines: [DiffLine], note: String) {
        self.id = id
        self.path = path
        self.staged = staged
        self.lines = lines
        self.note = note
    }

    /// «línea 42», «líneas 42 a 45». Si ninguna quedó en el archivo, con el número de antes: «línea 40, borrada».
    public static func place(_ lines: [DiffLine]) -> String {
        let new = lines.compactMap(\.newNumber)
        let numbers = new.isEmpty ? lines.compactMap(\.oldNumber) : new
        guard let first = numbers.first, let last = numbers.last else { return String(localized: "sin número de línea") }
        // Como texto: un número de línea no lleva separador de miles.
        let (from, to) = (String(first), String(last))
        if new.isEmpty { return first == last ? String(localized: "línea \(from), borrada") : String(localized: "líneas \(from) a \(to), borradas") }
        return first == last ? String(localized: "línea \(from)") : String(localized: "líneas \(from) a \(to)")
    }

    public var place: String { Self.place(lines) }

    /// Fuera de su diff, un comentario sobre la parte preparada lo aclara: si después cambiaste el archivo, sus
    /// líneas están en otro lugar.
    public var fullPlace: String { staged ? String(localized: "\(place) (parte preparada con git add)") : place }

    /// La última línea del comentario en el diff de ahora, para mostrarlo debajo. Nil si esas líneas ya no están
    /// tal cual.
    public static func anchor(of lines: [DiffLine], in diff: [DiffLine]) -> Int? {
        guard let last = lines.last else { return nil }
        func same(_ a: DiffLine, _ b: DiffLine) -> Bool {
            a.kind == b.kind && a.oldNumber == b.oldNumber && a.newNumber == b.newNumber && a.text == b.text
        }
        // Casi siempre está en el mismo lugar.
        let end = diff.indices.contains(last.id) && same(diff[last.id], last) ? last.id : diff.firstIndex { same($0, last) }
        guard let end, end - lines.count + 1 >= 0 else { return nil }
        return zip(diff[(end - lines.count + 1)...end], lines).allSatisfy(same) ? diff[end].id : nil
    }
}

extension DiffLine {
    /// Se puede comentar: es una línea del archivo y no un encabezado ni una nota de git.
    public var isCommentable: Bool { kind != .hunk && kind != .note }
}

extension FileDiff {
    /// Las líneas entre dos (por su `id`), sin salir de la parte del diff donde empezaste: entre una parte y otra
    /// falta un pedazo del archivo.
    public func lines(from start: Int, to end: Int) -> [DiffLine] {
        guard lines.indices.contains(start), lines[start].isCommentable else { return [] }
        let step = end < start ? -1 : 1
        var picked: [DiffLine] = []
        for index in stride(from: start, through: min(max(end, 0), lines.count - 1), by: step) {
            guard lines[index].isCommentable else { break }
            picked.append(lines[index])
        }
        return step < 0 ? picked.reversed() : picked
    }
}

/// Los comentarios de un diff en un solo mensaje para la IA: archivo, línea, el código y lo que escribiste.
public enum DiffCommentMessage {
    /// Con más, alcanza con el principio: la IA tiene el archivo.
    static let maxLines = 30
    static let maxLineLength = 400

    public static func text(_ comments: [DiffComment]) -> String {
        let ordered = sorted(comments)
        let title = ordered.count == 1 ? String(localized: "Un comentario sobre los cambios:") : String(localized: "\(ordered.count) comentarios sobre los cambios:")
        let items = ordered.enumerated().map { index, comment in
            let number = ordered.count == 1 ? "" : "\(index + 1). "
            return "\(number)\(comment.path), \(comment.fullPlace):\n\(snippet(comment.lines))\n\(comment.note.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        return ([title] + items).joined(separator: "\n\n")
    }

    /// Los de un mismo archivo juntos y en orden, con los archivos en el orden en que los comentaste.
    static func sorted(_ comments: [DiffComment]) -> [DiffComment] {
        var paths: [String] = []
        for comment in comments where !paths.contains(comment.path) { paths.append(comment.path) }
        return paths.flatMap { path in
            comments.filter { $0.path == path }.sorted { ($0.staged ? 0 : 1, $0.lines.first?.id ?? 0) < ($1.staged ? 0 : 1, $1.lines.first?.id ?? 0) }
        }
    }

    private static func snippet(_ lines: [DiffLine]) -> String {
        var rows = lines.prefix(maxLines).map { line in
            let sign = switch line.kind {
            case .added: "+"
            case .removed: "-"
            default: " "
            }
            return sign + (line.text.count > maxLineLength ? line.text.prefix(maxLineLength) + "…" : line.text)
        }
        if lines.count > maxLines { rows.append(String(localized: "… (\(lines.count - maxLines) líneas más)")) }
        let code = rows.joined(separator: "\n")
        // Un archivo Markdown puede tener sus propias comillas: la cerca tiene que ser más larga.
        var fence = "```"
        while code.contains(fence) { fence += "`" }
        return "\(fence)diff\n\(code)\n\(fence)"
    }
}
