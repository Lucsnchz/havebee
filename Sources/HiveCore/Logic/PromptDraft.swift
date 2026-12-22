import Foundation

/// Si a un agente le quedó un pedido a medio escribir, según lo que tecleaste desde el último envío. No sabe
/// dónde está el cursor ni lo que completa el agente: ante la duda dice que sí, porque lo peor que pasa es
/// esperar de más.
public struct PromptDraft: Equatable, Sendable {
    /// Lo escrito, sin las letras: un espacio, un salto de línea o una «x» por carácter.
    private var shape: [UInt8] = []
    private var inPaste = false

    private static let letter = UInt8(ascii: "x"), space = UInt8(ascii: " "), newline = UInt8(ascii: "\n")

    public init() {}

    /// Una o dos letras suelen ser la respuesta a un menú («1», «y»), no un pedido.
    public var hasText: Bool { shape.lazy.filter { $0 == Self.letter }.prefix(3).count == 3 }

    /// Si quedó cualquier letra: lo que se escriba ahora se le pegaría («no» y «dale» llegarían como «nodale»).
    public var hasAnyLetter: Bool { shape.contains(Self.letter) }

    public mutating func type(_ bytes: ArraySlice<UInt8>) {
        guard inPaste || !TerminalInput.isSubmit(bytes) else {
            shape = []
            return
        }
        var i = bytes.startIndex
        while i < bytes.endIndex {
            guard bytes[i] == 0x1B else {
                byte(bytes[i])
                i += 1
                continue
            }
            guard i + 1 < bytes.endIndex else { return }
            if bytes[i + 1] == UInt8(ascii: "["), let csi = TerminalInput.parseCSI(bytes, from: i + 2) {
                sequence(csi.parameters, final: csi.final)
                i = csi.end
            } else {
                switch bytes[i + 1] {
                case 0x0D: shape.append(Self.newline)       // ⇧Enter
                case 0x7F, 0x08: deleteWord()               // ⌥⌫
                default: break                              // ⌥← y las demás
                }
                i += 2
            }
        }
    }

    private mutating func byte(_ byte: UInt8) {
        switch byte {
        case 0x0A, 0x0D: shape.append(Self.newline)
        case _ where inPaste && byte < 0x20: shape.append(Self.space)
        case 0x03: shape = []                               // Ctrl+C
        case 0x15: deleteLine()                             // Ctrl+U y ⌘⌫
        case 0x17: deleteWord()                             // Ctrl+W
        case 0x7F, 0x08: _ = shape.popLast()
        case 0x20: shape.append(Self.space)
        case 0x21...0x7E, 0xC0...: shape.append(Self.letter)
        default: break                                      // lo que sigue de un carácter UTF-8, y otros controles
        }
    }

    private mutating func sequence(_ parameters: String, final: UInt8) {
        if final == UInt8(ascii: "~") {
            if parameters == "200" { inPaste = true } else if parameters == "201" { inPaste = false }
            return
        }
        guard final == UInt8(ascii: "u"), let key = TerminalInput.kittyKey(parameters), !key.isRelease else { return }
        let (option, control, command) = (key.modifiers & 2 != 0, key.modifiers & 4 != 0, key.modifiers & 8 != 0)
        switch key.code {
        case 13: shape.append(Self.newline)
        case 127 where command: deleteLine()
        case 127 where option || control: deleteWord()
        case 0..<0x80 where control: byte(UInt8(key.code) & 0x1F)
        case 0..<0x80 where !option && !command: byte(UInt8(key.code))
        case 0x80..<0xE000 where !option && !control && !command: shape.append(Self.letter)
        default: break
        }
    }

    private mutating func deleteWord() {
        while let last = shape.last, last != Self.letter { shape.removeLast() }
        while shape.last == Self.letter { shape.removeLast() }
    }

    private mutating func deleteLine() {
        shape = shape.lastIndex(of: Self.newline).map { Array(shape[...$0]) } ?? []
    }
}
