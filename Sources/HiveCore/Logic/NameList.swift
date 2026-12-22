/// Nombres en una frase: «tienda», «panel» y 2 más.
public enum NameList {
    public static func text(_ names: [String], limit: Int = 3, quoted: Bool = true) -> String {
        let shown = names.prefix(limit).map { quoted ? "«\($0)»" : $0 }
        if names.count > limit { return more(shown, names.count - limit) }
        guard let last = shown.last, shown.count > 1 else { return shown.joined() }
        let first = shown.dropLast().joined(separator: ", ")
        return String(localized: "\(first) y \(last)", comment: "tienda, panel y docs")
    }

    /// «tienda, panel y 2 más».
    static func more(_ shown: [String], _ rest: Int) -> String {
        let first = shown.joined(separator: ", ")
        return String(localized: "\(first) y \(rest) más", comment: "tienda, panel y 2 más")
    }
}
