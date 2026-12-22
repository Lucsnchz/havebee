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
    /// Sesiones donde escribiste algo y no lo mandaste.
    public var unsent: [String]
    /// Lo que sigue sin Havebee, a cargo del guardián.
    public var continuing: [String]
    /// Dónde más se perdería lo escrito si en lugar de seguir se cortara.
    public var unsentIfCut: [String] = []

    public init(resuming: [String] = [], cut: [String] = [], lost: [String] = [], operations: [String] = [], unsent: [String] = [],
                continuing: [String] = []) {
        self.resuming = resuming
        self.cut = cut
        self.lost = lost
        self.operations = operations
        self.unsent = unsent
        self.continuing = continuing
    }

    /// No se corta nada (puede haber algo sin mandar, o que sigue solo).
    public var isEmpty: Bool { resuming.isEmpty && cut.isEmpty && lost.isEmpty && operations.isEmpty }

    public struct Line: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case resumes, stops, unsent, continues }
        public let kind: Kind
        public let text: String
    }

    /// Primero lo que no vuelve.
    public var lines: [Line] {
        var lines: [Line] = []
        if !lost.isEmpty {
            lines.append(Line(kind: .stops, text: lost.count == 1 ? String(localized: "Se corta y no vuelve solo: \(Self.list(lost))") : String(localized: "Se cortan y no vuelven solos: \(Self.list(lost))")))
        }
        if !operations.isEmpty {
            lines.append(Line(kind: .stops, text: String(localized: "Queda a medias: \(Self.list(operations, quoted: false))")))
        }
        if !cut.isEmpty {
            lines.append(Line(kind: .stops, text: cut.count == 1 ? String(localized: "Se corta a mitad de lo que hacía: \(Self.list(cut))") : String(localized: "Se cortan a mitad de lo que hacían: \(Self.list(cut))")))
        }
        if !resuming.isEmpty {
            lines.append(Line(kind: .resumes, text: resuming.count == 1 ? String(localized: "Se corta y se retoma al abrirla: \(Self.list(resuming))") : String(localized: "Se cortan y se retoman al abrirlas: \(Self.list(resuming))")))
        }
        if !continuing.isEmpty {
            lines.append(Line(kind: .continues, text: continuing.count == 1 ? String(localized: "Sigue trabajando mientras tanto: \(Self.list(continuing))") : String(localized: "Siguen trabajando mientras tanto: \(Self.list(continuing))")))
        }
        if !unsent.isEmpty {
            lines.append(Line(kind: .unsent, text: String(localized: "Se pierde lo que escribiste sin mandar en \(Self.list(unsent))")))
        }
        return lines
    }

    /// Lo que se pierde solo si se corta lo que puede seguir.
    public var cutWarning: String? {
        unsentIfCut.isEmpty ? nil : String(localized: "Si cortás todo, se pierde además lo que escribiste sin mandar en \(Self.list(unsentIfCut))")
    }

    static func list(_ names: [String], quoted: Bool = true) -> String { NameList.text(names, quoted: quoted) + "." }
}

/// Cuándo hubo un rato seguido sin nada corriendo.
public struct CalmWatch: Equatable, Sendable {
    private var since: Date?

    public init() {}

    /// Se llama cada tanto. `lastTouch`: la última vez que usaste el teclado o el mouse en la app.
    public mutating func isCalm(for needed: TimeInterval, busy: Bool, lastTouch: Date?, now: Date) -> Bool {
        guard !busy else {
            since = nil
            return false
        }
        let start = since ?? now
        since = start
        return now.timeIntervalSince(max(start, lastTouch ?? .distantPast)) >= needed
    }
}
