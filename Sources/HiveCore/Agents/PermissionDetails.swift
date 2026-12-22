import Foundation

/// Un pedido de permiso de Claude, entero, para contestarlo sin abrir la sesión. No resume ni saltea nada:
/// lo que no se puede mostrar exacto no se contesta desde ahí (ver `fits`).
public struct PermissionDetails: Equatable, Sendable {
    /// Un dato del pedido. Sin nombre, es lo principal: el comando.
    public struct Part: Equatable, Sendable {
        public let label: String?
        public let text: String

        public var lines: [String] { text.components(separatedBy: "\n") }
    }

    /// «Pide permiso para correr un comando».
    public let title: String
    public let parts: [Part]
    /// Entra en la tarjeta y se ve tal cual es.
    public let fits: Bool

    static let characterLimit = 10_000
    static let lineLimit = 400

    /// `payload`: lo que recibe el hook PermissionRequest. `directory`: la carpeta de la sesión, para decir si es en otra.
    /// Nil si no es un permiso de una herramienta (una pregunta o un plan se contestan en la sesión) o si Claude
    /// está en un modo que nunca pregunta: ahí lo que no está permitido se rechaza solo.
    public init?(payload: JSONValue, directory: String) {
        guard let tool = payload["tool_name"]?.string, !tool.isEmpty, !PermissionRequestKey.answeredByYou.contains(tool),
              let input = payload["tool_input"]?.object, payload["permission_mode"]?.string != "dontAsk" else { return nil }
        title = String(localized: "Pide permiso para \(Self.visible(Self.action(tool)))")
        var parts = input.sorted { Self.order($0.key) < Self.order($1.key) }.map { key, value in
            Part(label: key == Self.main ? nil : Self.labels[key] ?? Self.visible(key), text: Self.visible(Self.text(value)))
        }
        if parts.isEmpty { parts = [Part(label: nil, text: String(localized: "No dice nada más."))] }
        if let cwd = payload["cwd"]?.string, !cwd.isEmpty, !samePath(cwd, directory) {
            parts.append(Part(label: String(localized: "En otra carpeta"), text: Self.visible(cwd)))
        }
        if let agent = payload["agent_id"]?.string, !agent.isEmpty {
            parts.append(Part(label: String(localized: "Lo pide"), text: payload["agent_type"]?.string.map { String(localized: "Un subagente: \(Self.visible($0))") } ?? String(localized: "Un subagente")))
        }
        self.parts = parts
        fits = input.values.allSatisfy(Self.isExact) && parts.map(\.text.count).reduce(0, +) <= Self.characterLimit
            && parts.map(\.lines.count).reduce(0, +) <= Self.lineLimit
    }

    private static let main = "command"

    /// Lo que decide va arriba; lo que explica Claude, al final y como suyo.
    private static let known: [(key: String, label: String)] = [
        ("file_path", String(localized: "Archivo")), ("notebook_path", String(localized: "Archivo")), ("url", String(localized: "Dirección")), ("query", String(localized: "Búsqueda")),
        ("dangerouslyDisableSandbox", String(localized: "Sin las restricciones de Claude (sandbox)")), ("run_in_background", String(localized: "En segundo plano")),
        ("replace_all", String(localized: "En todo el archivo")), ("old_string", String(localized: "Saca")), ("new_string", String(localized: "Pone")), ("content", String(localized: "Contenido")),
        ("prompt", String(localized: "Pedido")),
    ]
    private static let labels = Dictionary(uniqueKeysWithValues: known.map { ($0.key, $0.label) } + [("description", String(localized: "Según Claude"))])

    private static func order(_ key: String) -> (Int, String) {
        if key == main { return (0, key) }
        if key == "description" { return (known.count + 2, key) }
        return ((known.firstIndex { $0.key == key } ?? known.count) + 1, key)
    }

    private static func action(_ tool: String) -> String {
        switch tool {
        case "Bash": String(localized: "correr un comando")
        case "Edit", "MultiEdit", "NotebookEdit": String(localized: "editar un archivo")
        case "Write": String(localized: "escribir un archivo")
        case "Read": String(localized: "leer un archivo")
        case "WebFetch": String(localized: "abrir una página web")
        case "WebSearch": String(localized: "buscar en la web")
        case "Task", "Agent": String(localized: "lanzar un subagente")
        default: ToolAction(tool: tool, input: nil).map { $0.request == tool ? String(localized: "usar \(tool)") : $0.request } ?? tool
        }
    }

    private static func text(_ value: JSONValue) -> String {
        switch value {
        case .string(let text): return text
        case .bool(let value): return value ? String(localized: "sí") : String(localized: "no")
        default:
            let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
            return (try? JSONSerialization.data(withJSONObject: value.anyValue, options: options)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }

    /// Un número muy grande se leería redondeado.
    private static func isExact(_ value: JSONValue) -> Bool {
        switch value {
        case .number(let number): abs(number) < 1e15
        case .array(let items): items.allSatisfy(isExact)
        case .object(let fields): fields.values.allSatisfy(isExact)
        case .string, .bool, .null: true
        }
    }

    /// El texto con lo que no se ve a la vista, como «\u{202E}»: un carácter invisible, uno que da vuelta la
    /// dirección o un espacio raro pueden hacer que se lea otra cosa que la que va a correr.
    static func visible(_ text: String) -> String {
        var result = "", marks = 0
        for scalar in text.unicodeScalars {
            let isMark = [.nonspacingMark, .enclosingMark, .spacingMark].contains(scalar.properties.generalCategory)
            marks = isMark ? marks + 1 : 0
            switch scalar {
            case "\n": result += "\n"
            case "\t": result += "    "
            // Muchas marcas en una misma letra tapan los renglones de al lado.
            case _ where isHidden(scalar) || marks > 2: result += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static let hidden: Set<Unicode.GeneralCategory> = [
        .control, .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator,
    ]
    /// Los alfabetos que se escriben de derecha a izquierda cambian de lugar lo que tienen al lado.
    private static let rightToLeft: [ClosedRange<UInt32>] = [0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF]

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        // El que le da color a un emoji: suelto no cambia nada.
        if scalar.value == 0xFE0F || scalar == " " { return false }
        let properties = scalar.properties
        // El braille vacío y el lugar de un objeto son símbolos para Unicode, pero se dibujan como un espacio.
        return hidden.contains(properties.generalCategory) || properties.generalCategory == .spaceSeparator
            || properties.isDefaultIgnorableCodePoint || [0x2800, 0xFFFC].contains(scalar.value) || rightToLeft.contains { $0.contains(scalar.value) }
    }
}
