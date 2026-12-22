import Foundation

/// Tus pedidos de una conversación, en una línea cada uno, para elegir a cuál volver.
public struct PromptList: Equatable, Sendable {
    public struct Prompt: Identifiable, Equatable, Sendable {
        /// La entrada del historial.
        public let id: UUID
        public let date: Date
        public let line: String
    }

    public struct Day: Identifiable, Equatable, Sendable {
        public var id: UUID { prompts[0].id }
        public let label: String
        public let prompts: [Prompt]
    }

    /// Lo más nuevo primero.
    public let days: [Day]

    public init(_ entries: [HistoryEntry], now: Date = Date(), calendar: Calendar = .current) {
        var days: [(label: String, prompts: [Prompt])] = []
        for entry in entries.reversed() where entry.role == .user {
            let label = HistoryExport.dayLabel(entry.date, now: now, calendar: calendar)
            let prompt = Prompt(id: entry.id, date: entry.date, line: Self.line(entry.text))
            if days.last?.label == label { days[days.count - 1].prompts.append(prompt) } else { days.append((label, [prompt])) }
        }
        self.days = days.map { Day(label: $0.label, prompts: $0.prompts) }
    }

    /// El pedido en una línea: sin Markdown y cortado en una palabra.
    static func line(_ text: String, limit: Int = 60) -> String {
        // Con el principio sobra, y no hay que limpiar un registro entero pegado en el pedido. Entran varias
        // imágenes, que traen una ruta larga.
        let start = String(text.prefix(1_500))
        let flat = HistoryExport.withoutMarkdown(ConversationTerminalRenderer.displayMessage(start, role: .user))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > limit else { return flat }
        let cut = flat.prefix(limit)
        // Una sola palabra larga (una ruta, una URL) se corta donde caiga.
        let end = cut.lastIndex(of: " ").flatMap { cut.distance(from: cut.startIndex, to: $0) > limit / 2 ? $0 : nil } ?? cut.endIndex
        return cut[..<end] + "…"
    }
}
