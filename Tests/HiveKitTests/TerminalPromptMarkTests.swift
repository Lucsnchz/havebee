import SwiftTerm
import Testing

/// Por qué «Tus pedidos» está solo en el Historial y la terminal no tiene ⌘↑ ni ⌘↓: una marca puesta al
/// mandar Enter (OSC 133;P;k=i) no se queda en el pedido. Lo que dibuja cada uno está tomado de Claude Code
/// 2.1.354 y Codex 0.179.0, corriendo contra un servidor de prueba.
@Suite("Terminal: una marca en cada pedido no alcanza para volver a él")
struct TerminalPromptMarkTests {
    private let mark = "\u{1B}]133;P;k=i\u{07}"
    private let prompt = "❯ Validá el stock"

    private func terminal(rows: Int) -> Terminal {
        HeadlessTerminal(options: TerminalOptions(cols: 60, rows: rows, scrollback: 500)) { _ in }.terminal
    }

    private func rows(of terminal: Terminal) -> [(text: String, isMarked: Bool)] {
        var rows: [(String, Bool)] = []
        while let line = terminal.bufferLine(atRow: rows.count) {
            rows.append((line.translateToString(trimRight: true), !terminal.semanticPromptMarks(at: rows.count).isEmpty))
        }
        return rows
    }

    @Test("Claude vuelve a dibujar la pantalla cuando cambia el alto: la marca queda en otro renglón")
    func claude() {
        let terminal = terminal(rows: 20)
        let chat = (1...30).map { "renglón \($0)" } + [prompt]
        terminal.feed(text: chat.joined(separator: "\r\n"))
        let cursor = terminal.getCursorLocation()
        terminal.feed(text: mark)
        #expect(terminal.getCursorLocation() == cursor)
        // La respuesta y, abajo, su cuadro de escritura, con el cursor adentro.
        let rest = (1...6).map { "respuesta \($0)" } + ["────", "❯", "────", "? for shortcuts"]
        let intoBox = "\u{1B}[2A\r\u{1B}[2C"
        terminal.feed(text: "\r\n" + rest.joined(separator: "\r\n") + intoBox)
        #expect(rows(of: terminal).filter(\.isMarked).map(\.text) == [prompt], "mientras nada cambia, sirve")

        // Achicar y agrandar la ventana.
        for height in [12, 26] {
            terminal.resize(cols: 60, rows: height)
            let screen = (chat + rest).suffix(height).map { "\u{1B}[2K\($0)" }.joined(separator: "\r\n")
            terminal.feed(text: "\u{1B}[H" + screen + intoBox)
        }
        let after = rows(of: terminal)
        #expect(after.contains { $0.text == prompt && !$0.isMarked })
        #expect(!after.contains { $0.text == prompt && $0.isMarked })
    }

    @Test("Codex escribe el pedido más arriba y deja su cuadro donde está, con la marca")
    func codex() {
        let terminal = terminal(rows: 20)
        terminal.feed(text: "\u{1B}[17;1H› Validá el stock")
        terminal.feed(text: mark)
        for line in ["› Validá el stock"] + (1...30).map({ "• respuesta \($0)" }) {
            terminal.feed(text: "\u{1B}[1;14r\u{1B}[14;1H\r\n\u{1B}[K\(line)\u{1B}[r")
        }
        terminal.feed(text: "\u{1B}[17;1H\u{1B}[K› Ask Codex to do anything")
        let after = rows(of: terminal)
        #expect(after.contains { $0.text == "› Validá el stock" && !$0.isMarked })
        #expect(after.filter(\.isMarked).map(\.text) == ["› Ask Codex to do anything"])
    }
}
