import Foundation

/// Con qué modelo va una sesión, cuánto contexto ocupa y cuántas líneas cambió, en palabras. Lo que el agente
/// no informó no aparece.
public struct SessionUsageText: Equatable, Sendable {
    /// «Sonnet 5.6».
    public let model: String?
    /// «medio».
    public let effort: String?
    public let contextPercent: Double?
    public let linesAdded: Int
    public let linesRemoved: Int

    /// nil si no hay nada para mostrar.
    public init?(_ usage: UsageSnapshot?) {
        guard let usage else { return nil }
        model = usage.model.flatMap(Self.modelName)
        effort = usage.effort.flatMap(Self.effortName)
        contextPercent = usage.contextPercent
        linesAdded = usage.linesAdded ?? 0
        linesRemoved = usage.linesRemoved ?? 0
        if model == nil && effort == nil && contextPercent == nil && !changedLines { return nil }
    }

    private var changedLines: Bool { linesAdded + linesRemoved > 0 }
    private var context: Int? { contextPercent.map { Int($0.rounded()) } }

    /// Las partes para una línea, con la del contexto aparte porque se destaca cuando está por llenarse.
    /// `short`: para una tarjeta angosta, sin el esfuerzo.
    public func parts(short: Bool = false) -> (agent: String?, context: String?, lines: String?) {
        let named = model.map { [$0, short ? nil : effort].compactMap(\.self).joined(separator: " ") }
        let agent = named ?? effort.map { "Esfuerzo \($0)" }
        return (agent, context.map { "\(agent == nil ? "Contexto" : "contexto") \($0) %" }, changedLines ? "+\(linesAdded) −\(linesRemoved)" : nil)
    }

    /// Para la ayuda y VoiceOver: «Sonnet 5.6, esfuerzo medio, 62 % del contexto ocupado, 120 líneas agregadas y 30 sacadas».
    public var spoken: String {
        [model, effort.map { "esfuerzo \($0)" }, context.map { "\($0) % del contexto ocupado" },
         changedLines ? "\(linesAdded == 1 ? "1 línea agregada" : "\(linesAdded) líneas agregadas") y \(linesRemoved == 1 ? "1 sacada" : "\(linesRemoved) sacadas")" : nil]
            .compactMap(\.self).joined(separator: ", ")
    }

    /// Sin lo que Claude le agrega entre paréntesis: «Opus 5.6 (1M context)».
    static func modelName(_ raw: String) -> String? {
        let name = raw.prefix { $0 != "(" }.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    static func effortName(_ raw: String) -> String? {
        switch raw {
        case "low": "bajo"
        case "medium": "medio"
        case "high": "alto"
        case "xhigh": "muy alto"
        case "max": "máximo"
        // Uno nuevo se muestra con el nombre que le puso Claude.
        default: raw.isEmpty ? nil : raw
        }
    }
}
