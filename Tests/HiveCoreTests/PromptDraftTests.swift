import Foundation
import Testing
@testable import HiveCore

@Suite("Un pedido a medio escribir")
struct PromptDraftTests {
    /// Si queda algo escrito después de mandar eso, de a una tecla o pegado por envío.
    private func leavesText(_ sends: String...) -> Bool {
        var draft = PromptDraft()
        for send in sends { draft.type(Array(send.utf8)[...]) }
        return draft.hasText
    }

    @Test("Lo escrito cuenta hasta que lo mandás")
    func typing() {
        #expect(!PromptDraft().hasText)
        #expect(leavesText("Q", "u", "i", "e", "r", "o"))
        #expect(!leavesText("Quiero que cambies el checkout", "\r"))
        #expect(!leavesText("Quiero que cambies el checkout\r"))
        #expect(!leavesText("Quiero", "\u{1B}[13u"), "Enter en el protocolo de kitty")
        #expect(leavesText("Listo", "\r", "Ahora"))
        // Un salto de línea no manda nada.
        #expect(leavesText("Quiero", "\u{1B}\r"))
        #expect(leavesText("Quiero", "\u{1B}[13;2u"))
        // Pegado: ni sus saltos de línea ni sus caracteres raros mandan o borran.
        #expect(leavesText("\u{1B}[200~uno\rdos\u{03}\u{1B}[201~"))
        #expect(leavesText("\u{1B}[200~", "uno\rdos\r", "\u{1B}[201~"))
        #expect(!leavesText("\u{1B}[200~uno\rdos\u{1B}[201~", "\r"))
    }

    @Test("Moverse, las teclas de un menú y soltar una tecla no son texto")
    func notText() {
        #expect(!leavesText("\u{1B}[A", "\u{1B}[B", "\u{1B}b", "\u{1B}[1;3C", "\t", "\u{1B}"))
        #expect(!leavesText("1"))
        #expect(!leavesText("\u{1B}[97;1:3u", "\u{1B}[98;1:3u", "\u{1B}[99;1:3u"))
    }

    @Test("Una sola letra ya se pegaría a lo que se escriba después; al mandarla o borrarla, no")
    func anyLetter() {
        var draft = PromptDraft()
        #expect(!draft.hasAnyLetter)
        draft.type(Array("no".utf8)[...])
        #expect(draft.hasAnyLetter && !draft.hasText)
        draft.type([0x7F])
        #expect(draft.hasAnyLetter)
        draft.type([0x7F])
        #expect(!draft.hasAnyLetter)
        draft.type(Array("n".utf8)[...])
        draft.type([13])
        #expect(!draft.hasAnyLetter)
    }

    @Test("Borrarlo entero lo saca, de a letras, de a palabras o de a renglones")
    func deleting() {
        #expect(!leavesText("añoñ", "\u{7F}", "\u{7F}", "\u{7F}", "\u{7F}"))
        #expect(!leavesText("hola qué tal", "\u{1B}\u{7F}", "\u{17}", "\u{1B}[127;3u"))
        #expect(leavesText("hola qué tal", "\u{1B}\u{7F}"))
        #expect(!leavesText("hola qué tal", "\u{15}"))
        #expect(!leavesText("hola qué tal", "\u{1B}[117;5u"))
        #expect(leavesText("primera", "\u{1B}\r", "segunda", "\u{15}"), "queda el renglón de arriba")
        #expect(!leavesText("primera", "\u{1B}\r", "segunda", "\u{03}"))
        #expect(!leavesText("primera", "\u{1B}[99;5u"))
        // De más no pasa nada.
        #expect(leavesText("\u{7F}", "\u{17}", "\u{15}", "hola"))
    }
}
