/// Nombres en una frase: «tienda», «panel» y 2 más.
public enum NameList {
    public static func text(_ names: [String], limit: Int = 3, quoted: Bool = true) -> String {
        let shown = names.prefix(limit).map { quoted ? "«\($0)»" : $0 }
        if names.count > limit { return shown.joined(separator: ", ") + " y \(names.count - limit) más" }
        guard let last = shown.last, shown.count > 1 else { return shown.joined() }
        return shown.dropLast().joined(separator: ", ") + " y " + last
    }
}
