import Foundation
@testable import HiveCore
import Testing

@Suite("Lo que el guardián guarda de cada terminal")
struct OutputLogTests {
    private let wide = TerminalSize(columns: 120, rows: 40)
    private let narrow = TerminalSize(columns: 80, rows: 24)

    private func everything(_ log: OutputLog) -> [UInt8] {
        var out: [UInt8] = []
        while case let part = log.read(from: log.start + out.count, limit: 777), !part.isEmpty { out += part }
        return out
    }

    private func modes(_ text: String) -> TerminalModes {
        var modes = TerminalModes()
        Array(text.utf8).forEach { modes.read($0) }
        return modes
    }

    @Test("Mientras entra, guarda todo y sabe por dónde va cada uno")
    func keepsEverything() {
        var log = OutputLog(capacity: 1000, size: wide)
        log.append(Array("hola ".utf8))
        log.append(Array("mundo".utf8))
        #expect(log.start == 0 && log.end == 10 && !log.isTrimmed && log.preamble.isEmpty)
        #expect(String(decoding: log.read(from: 5, limit: 100), as: UTF8.self) == "mundo")
        #expect(log.read(from: 10, limit: 100).isEmpty)
    }

    @Test("Cuando no entra, tira lo más viejo y corta al final de un renglón")
    func trims() {
        var log = OutputLog(capacity: 4096, size: wide)
        var all: [UInt8] = []
        for n in 0..<2000 {
            let line = Array("renglón \(n) ñandú\r\n".utf8)
            all += line
            log.append(line)
            #expect(log.end - log.start <= 4096 + line.count)
        }
        #expect(log.isTrimmed && log.end == all.count)
        #expect(everything(log) == Array(all[log.start...]))
        #expect(all[log.start - 1] == 0x0A)
    }

    @Test("Lo que alguien todavía no leyó no se tira")
    func keepsWhatIsUnread() {
        var log = OutputLog(capacity: 100, size: wide)
        log.append(Array(repeating: 0x61, count: 500), keeping: 0)
        #expect(log.start == 0 && log.end == 500)
        log.append([0x0A], keeping: 300)
        #expect(log.start <= 300 && log.start > 0)
        log.append([0x0A])
        #expect(log.end - log.start <= 100)
    }

    @Test("Sin renglones cerca corta entre dos caracteres, nunca en el medio de uno ni de una secuencia")
    func cutsBetweenCharacters() {
        for piece in ["ñ", "日本", "\u{1B}[38;5;12mx", "\u{1B}]0;un título\u{07}", "👩‍💻"] {
            var log = OutputLog(capacity: 200, size: wide)
            var all: [UInt8] = []
            for _ in 0..<400 {
                for byte in Array(piece.utf8) {
                    all.append(byte)
                    log.append([byte])
                }
            }
            #expect(log.isTrimmed)
            let first = all[log.start]
            #expect(first & 0xC0 != 0x80, "\(piece)")
            #expect(modes(String(decoding: all[..<log.start], as: UTF8.self)).isBetweenCharacters, "\(piece)")
        }
    }

    @Test("Los cambios de tamaño quedan en su lugar, y al tirar lo viejo queda el que valía")
    func sizes() {
        var log = OutputLog(capacity: 200, size: narrow)
        log.append(Array(repeating: 0x61, count: 50) + [0x0A])
        log.resize(wide)
        log.resize(wide)
        log.append(Array("b\n".utf8))
        #expect(log.sizes == [.init(offset: 0, size: narrow), .init(offset: 51, size: wide)])
        #expect(log.nextResize(after: 0)?.offset == 51 && log.nextResize(after: 51) == nil)
        #expect(log.size(at: 50) == narrow && log.size(at: 51) == wide)
        // Dos seguidos sin nada en el medio: vale el último.
        log.resize(narrow)
        log.resize(TerminalSize(columns: 90, rows: 30))
        #expect(log.sizes.count == 3 && log.size.columns == 90)
        for _ in 0..<300 { log.append(Array("c\n".utf8)) }
        #expect(log.sizes == [.init(offset: log.start, size: TerminalSize(columns: 90, rows: 30))])
    }

    @Test("Recuerda en qué quedó la terminal: cómo se pega, el mouse, la pantalla y el título", arguments: [
        ("\u{1B}[?2004h", "\u{1B}[?2004h"),
        ("\u{1B}[?25;2004h\u{1B}[?25l", "\u{1B}[?2004h\u{1B}[?25l"),
        ("\u{1B}[?1049h\u{1B}[?1000h\u{1B}[?1006h", "\u{1B}[?1049h\u{1B}[?1000h\u{1B}[?1006h"),
        ("\u{1B}[>1u\u{1B}[>5u\u{1B}[<u", "\u{1B}[>1u"),
        ("\u{1B}[>4;2m", "\u{1B}[>4;2m"),
        ("\u{1B}[31m\u{1B}[1m", "\u{1B}[31m\u{1B}[1m"),
        ("\u{1B}[31m\u{1B}[0m", ""),
        ("\u{1B}[31m\u{1B}[0;32m", "\u{1B}[0;32m"),
        ("\u{1B}]0;Uno\u{07}\u{1B}]2;Dos\u{1B}\\", "\u{1B}]2;Dos\u{07}"),
        ("\u{1B}[3;20r\u{1B}(0\u{1B}[2 q", "\u{1B}[3;20r\u{1B}(0\u{1B}[2 q"),
        ("\u{1B}[?2004h\u{1B}[3;20r\u{1B}[!p", "\u{1B}[?2004h"),
        ("\u{1B}[?2004h\u{1B}[31m\u{1B}c", ""),
        ("texto \u{1B}[2J\u{1B}[H\u{1B}[5A nada que recordar", ""),
        // Un programa que copia al portapapeles o manda una imagen no se repite.
        ("\u{1B}]52;c;aG9sYQ==\u{07}\u{1B}_Gf=100;AAAA\u{1B}\\", ""),
    ])
    func remembers(_ output: String, _ expected: String) {
        #expect(String(decoding: modes(output).restoring, as: UTF8.self) == expected)
    }

    @Test("Una secuencia cortada o rara no lo confunde con lo que sigue")
    func garbled() {
        #expect(modes("\u{1B}[?20").isBetweenCharacters == false)
        #expect(String(decoding: modes("\u{1B}[?20\u{1B}[?2004h").restoring, as: UTF8.self) == "\u{1B}[?2004h")
        #expect(String(decoding: modes("\u{1B}]0;sin fin\u{1B}[?2004h").restoring, as: UTF8.self) == "\u{1B}[?2004h")
        var broken = TerminalModes()
        ([0xE2, 0x82, 0x1B] + Array("[?2004h".utf8)).forEach { broken.read($0) }
        #expect(broken.isBetweenCharacters && !broken.restoring.isEmpty)
        var endless = TerminalModes()
        (Array("\u{1B}]0;".utf8) + Array(repeating: 0x61, count: 10_000) + [0x07]).forEach { endless.read($0) }
        #expect(endless.isBetweenCharacters && endless.restoring.isEmpty)
    }

    @Test("Lo guardado empieza con los modos que ya no están en lo que quedó")
    func preamble() {
        var log = OutputLog(capacity: 256, size: wide)
        log.append(Array("\u{1B}[?2004h\u{1B}]2;Tienda\u{07}".utf8))
        for n in 0..<100 { log.append(Array("línea \(n)\r\n".utf8)) }
        #expect(String(decoding: log.preamble, as: UTF8.self) == "\u{1B}[?2004h\u{1B}]2;Tienda\u{07}")
    }

    @Test("Los mensajes se arman igual aunque lleguen de a un byte, y uno desconocido se saltea")
    func inbox() throws {
        let sent = GuardianMessage.output.framed(Array("hola".utf8)) + Data([200, 0, 0, 0, 2, 1, 2]) + GuardianMessage.live.framed()
            + GuardianMessage.ended.framed(json: GuardianEnding(code: 3))
        for size in [1, 3, 7, 1000] {
            var inbox = GuardianInbox()
            var kinds: [GuardianMessage?] = []
            var texts: [String] = []
            for from in stride(from: 0, to: sent.count, by: size) {
                Array(sent[from..<min(from + size, sent.count)]).withUnsafeBytes { inbox.add($0) }
                while let message = try inbox.next() {
                    kinds.append(message.kind)
                    if message.kind == .output { texts.append(String(decoding: message.payload, as: UTF8.self)) }
                }
            }
            #expect(kinds == [.output, nil, .live, .ended] && texts == ["hola"])
        }
        var garbled = GuardianInbox()
        [UInt8](repeating: 0xFF, count: 5).withUnsafeBytes { garbled.add($0) }
        #expect(throws: GuardianInbox.Garbled.self) { _ = try garbled.next() }
    }
}
