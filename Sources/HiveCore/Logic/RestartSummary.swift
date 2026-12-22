import Foundation

/// Qué pasa con lo que está corriendo si Havebee se reinicia ahora.
public struct RestartSummary: Equatable, Sendable {
    /// Conversaciones trabajando que se retoman solas al volver a abrirlas.
    public var resuming: [String]
    /// Las que se cortan a mitad de algo y no siguen solas (esperan tu permiso, o Gemini).
    public var cut: [String]
    /// Comandos y procesos de terminales: hay que volver a arrancarlos.
    public var lost: [String]
    /// Lo que está haciendo Havebee y quedaría a medias, ya dicho («una operación de git»).
    public var operations: [String]

    public init(resuming: [String] = [], cut: [String] = [], lost: [String] = [], operations: [String] = []) {
        self.resuming = resuming
        self.cut = cut
        self.lost = lost
        self.operations = operations
    }

    public var isEmpty: Bool { resuming.isEmpty && cut.isEmpty && lost.isEmpty && operations.isEmpty }

    public struct Line: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case resumes, stops }
        public let kind: Kind
        public let text: String
    }

    /// Primero lo que no vuelve.
    public var lines: [Line] {
        var lines: [Line] = []
        if !lost.isEmpty {
            lines.append(Line(kind: .stops, text: (lost.count == 1 ? "Se corta y no vuelve solo: " : "Se cortan y no vuelven solos: ") + Self.list(lost)))
        }
        if !operations.isEmpty {
            lines.append(Line(kind: .stops, text: "Queda a medias: " + Self.list(operations, quoted: false)))
        }
        if !cut.isEmpty {
            lines.append(Line(kind: .stops, text: (cut.count == 1 ? "Se corta a mitad de lo que hacía: " : "Se cortan a mitad de lo que hacían: ") + Self.list(cut)))
        }
        if !resuming.isEmpty {
            lines.append(Line(kind: .resumes, text: (resuming.count == 1 ? "Se corta y se retoma al abrirla: " : "Se cortan y se retoman al abrirlas: ") + Self.list(resuming)))
        }
        return lines
    }

    /// «A», «B», «C» y 2 más.
    static func list(_ names: [String], limit: Int = 3, quoted: Bool = true) -> String {
        let shown = names.prefix(limit).map { quoted ? "«\($0)»" : $0 }
        if names.count > limit { return shown.joined(separator: ", ") + " y \(names.count - limit) más." }
        guard let last = shown.last, shown.count > 1 else { return shown.joined() + "." }
        return shown.dropLast().joined(separator: ", ") + " y " + last + "."
    }
}

/// Cuándo hubo unos segundos seguidos sin nada corriendo.
public struct CalmWatch: Equatable, Sendable {
    public let needed: TimeInterval
    private var since: Date?

    public init(needed: TimeInterval) { self.needed = needed }

    /// Se llama cada tanto. `lastTouch`: la última tecla que apretaste en la app.
    public mutating func isCalm(busy: Bool, lastTouch: Date?, now: Date) -> Bool {
        guard !busy else {
            since = nil
            return false
        }
        let start = since ?? now
        since = start
        return now.timeIntervalSince(max(start, lastTouch ?? .distantPast)) >= needed
    }
}
