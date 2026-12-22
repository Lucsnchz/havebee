import Foundation

/// En qué quedó una terminal después de lo que ya no se guarda de su salida: pantalla alternativa, cómo se pega,
/// el mouse, el teclado, el título. Sin esto, al rearmar una sesión larga un pegado de varios renglones se mandaría
/// de a uno, o el mouse dejaría de andar.
///
/// Lee la salida en orden y de a pedazos cortados en cualquier lado.
public struct TerminalModes: Sendable {
    private enum Place: Sendable {
        case ground, escape, charset, control, string, stringEscape
        case utf8(Int)
    }

    private var place = Place.ground
    /// La secuencia que se está leyendo, desde el ESC. Se corta en `longest`: ninguna que importe es tan larga.
    private var sequence: [UInt8] = []
    private static let longest = 4096

    /// Lo último que se dijo de cada cosa, en el orden en que se dijo.
    private var settings: [(key: String, bytes: [UInt8])] = []
    /// Los colores y estilos desde la última vez que volvieron a lo normal.
    private var style: [[UInt8]] = []
    /// Los modos de teclado apilados (protocolo de kitty).
    private var keyboard: [[UInt8]] = []

    public init() {}

    /// Si acá termina una secuencia y un carácter: se puede cortar.
    public var isBetweenCharacters: Bool {
        if case .ground = place { return true }
        return false
    }

    public mutating func read(_ byte: UInt8) {
        switch place {
        case .ground:
            switch byte {
            case 0x1B: start(.escape, byte)
            case 0xC2...0xDF: place = .utf8(1)
            case 0xE0...0xEF: place = .utf8(2)
            case 0xF0...0xF4: place = .utf8(3)
            default: break
            }
        case .utf8(let left):
            if byte == 0x1B {
                start(.escape, byte)
            } else if byte & 0xC0 == 0x80 {
                place = left > 1 ? .utf8(left - 1) : .ground
            } else {
                place = .ground
                read(byte)
            }
        case .escape:
            keep(byte)
            switch byte {
            case UInt8(ascii: "["): place = .control
            case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "_"), UInt8(ascii: "^"), UInt8(ascii: "X"): place = .string
            case 0x20...0x2F: place = .charset
            case 0x1B: start(.escape, byte)
            default: endEscape(byte)
            }
        case .charset:
            keep(byte)
            guard byte >= 0x30 else { return }
            if sequence.count == 3, sequence[1] == UInt8(ascii: "(") || sequence[1] == UInt8(ascii: ")") {
                set("charset \(sequence[1])", sequence)
            }
            place = .ground
        case .control:
            if byte == 0x1B { start(.escape, byte); return }
            if byte == 0x18 || byte == 0x1A { place = .ground; return }
            keep(byte)
            guard (0x40...0x7E).contains(byte) else { return }
            endControl(byte)
            place = .ground
        case .string:
            switch byte {
            case 0x07: endString(); place = .ground
            case 0x1B: place = .stringEscape
            case 0x18, 0x1A: place = .ground
            default: keep(byte)
            }
        case .stringEscape:
            if byte == UInt8(ascii: "\\") {
                endString()
                place = .ground
            } else {
                start(.escape, 0x1B)
                read(byte)
            }
        }
    }

    /// Lo que hay que mandarle a una terminal recién abierta para dejarla igual.
    public var restoring: [UInt8] {
        settings.flatMap(\.bytes) + keyboard.flatMap { $0 } + style.flatMap { $0 }
    }

    private mutating func start(_ next: Place, _ byte: UInt8) {
        sequence = [byte]
        place = next
    }

    private mutating func keep(_ byte: UInt8) {
        if sequence.count < Self.longest { sequence.append(byte) }
    }

    private mutating func set(_ key: String, _ bytes: [UInt8]) {
        settings.removeAll { $0.key == key }
        settings.append((key, bytes))
    }

    private mutating func endEscape(_ byte: UInt8) {
        switch byte {
        case UInt8(ascii: "c"):
            self = TerminalModes()
        case UInt8(ascii: "="), UInt8(ascii: ">"):
            set("keypad", sequence)
        default: break
        }
        place = .ground
    }

    private mutating func endControl(_ final: UInt8) {
        let body = String(decoding: sequence.dropFirst(2).dropLast(), as: UTF8.self)
        switch final {
        case UInt8(ascii: "h"), UInt8(ascii: "l"):
            // Cada modo aparte: `?25;2004h` y después `?25l` deja el 2004 prendido.
            let isPrivate = body.hasPrefix("?")
            for mode in (isPrivate ? String(body.dropFirst()) : body).split(separator: ";") where mode.allSatisfy(\.isNumber) {
                let prefix = isPrivate ? "?" : ""
                set("mode \(prefix)\(mode)", Array("\u{1B}[\(prefix)\(mode)\(Character(UnicodeScalar(final)))".utf8))
            }
        case UInt8(ascii: "m"):
            if body.hasPrefix(">") {
                set("keys", sequence)
            } else if body.isEmpty || body == "0" {
                style = []
            } else if !body.hasPrefix("?") {
                if body.hasPrefix("0;") { style = [] }
                style.append(sequence)
                // Un programa que nunca vuelve a lo normal: solo pesa lo último.
                if style.count > 64 { style.removeFirst(style.count - 64) }
            }
        case UInt8(ascii: "u"):
            if body.hasPrefix(">") {
                keyboard.append(sequence)
                if keyboard.count > 16 { keyboard.removeFirst() }
            } else if body.hasPrefix("<") {
                keyboard.removeLast(min(keyboard.count, max(Int(body.dropFirst()) ?? 1, 1)))
            } else if body.hasPrefix("=") {
                keyboard.append(sequence)
                if keyboard.count > 16 { keyboard.removeFirst() }
            }
        case UInt8(ascii: "q") where body.hasSuffix(" "):
            set("cursor", sequence)
        case UInt8(ascii: "r") where !body.hasPrefix("?"):
            // Mueve el cursor: va con lo demás, antes de que siga la salida.
            set("region", sequence)
        case UInt8(ascii: "p") where body == "!":
            settings.removeAll { ["region", "keypad", "mode ?6", "mode ?7", "mode ?25", "mode 4"].contains($0.key) || $0.key.hasPrefix("charset") }
            style = []
        default: break
        }
    }

    private mutating func endString() {
        guard sequence.count > 2, sequence.count < Self.longest, sequence[1] == UInt8(ascii: "]") else { return }
        let code = String(decoding: sequence.dropFirst(2).prefix { $0 != UInt8(ascii: ";") }, as: UTF8.self)
        // El título y la carpeta. El 0 es el título y el del ícono a la vez.
        guard ["0", "1", "2", "7"].contains(code) else { return }
        set("title \(code == "0" ? "2" : code)", sequence + [0x07])
    }
}
