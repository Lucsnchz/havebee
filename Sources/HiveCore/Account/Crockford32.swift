import Foundation

/// Base32 de Crockford: los códigos que se leen en pantalla y se escriben a mano. Solo números y letras
/// que no se confunden (sin I, L, O ni U); al leer, la O cuenta como 0 y la I y la L como 1.
public enum Crockford32 {
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)

    /// Los bits de `data` de a 5, del más alto al más bajo. Si sobran bits, se completan con ceros.
    public static func encode(_ data: Data) -> String {
        var out: [UInt8] = []
        var buffer = 0
        var bits = 0
        for byte in data {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[(buffer >> bits) & 31])
            }
            buffer &= (1 << bits) - 1
        }
        if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return String(decoding: out, as: UTF8.self)
    }

    /// Exactamente `count` bytes, o nil si hay un carácter que no es del alfabeto, si falta o sobra
    /// algo, o si los bits de relleno no son cero. Ignora mayúsculas, guiones y espacios.
    public static func decode(_ text: String, bytes count: Int) -> Data? {
        let symbols = normalized(text)
        guard symbols.count == (count * 8 + 4) / 5 else { return nil }
        var out = Data()
        var buffer = 0
        var bits = 0
        for symbol in symbols.utf8 {
            guard let value = alphabet.firstIndex(of: symbol) else { return nil }
            buffer = (buffer << 5) | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((buffer >> bits) & 0xFF))
            }
            buffer &= (1 << bits) - 1
        }
        guard out.count == count, buffer == 0 else { return nil }
        return out
    }

    /// En mayúsculas, sin guiones ni espacios, con O → 0 e I, L → 1.
    static func normalized(_ text: String) -> String {
        String(text.uppercased().compactMap { character -> Character? in
            switch character {
            case "-", " ": nil
            case "O": "0"
            case "I", "L": "1"
            default: character
            }
        })
    }

    /// En grupos separados por guiones, para leerlo y escribirlo más fácil: `K7Q2-M9XD-4FTR-8WPH`.
    public static func grouped(_ text: String, by size: Int = 4) -> String {
        stride(from: 0, to: text.count, by: size).map { start in
            let from = text.index(text.startIndex, offsetBy: start)
            return String(text[from..<(text.index(from, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex)])
        }.joined(separator: "-")
    }
}
