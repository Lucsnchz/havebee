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

    @Test("En Codex, Tab manda lo escrito, salvo que esté completando un archivo o un comando")
    func tab() {
        func leaves(_ sends: String..., tabSends: Bool = true) -> Bool {
            var draft = PromptDraft()
            for send in sends { draft.type(Array(send.utf8)[...], tabSends: tabSends) }
            return draft.hasText
        }
        #expect(!leaves("y después los tests", "\t"))
        #expect(!leaves("y después los tests", "\u{1B}[9u"), "Tab en el protocolo de kitty")
        #expect(leaves("y después los tests", "\t", tabSends: false))
        #expect(leaves("y después", "\t", "los tests"))
        // ⇧Tab cambia el modo, soltar la tecla no hace nada y un Tab pegado es texto.
        #expect(leaves("y después", "\u{1B}[Z") && leaves("y después", "\u{1B}[9;2u") && leaves("y después", "\u{1B}[9;1:3u"))
        #expect(leaves("\u{1B}[200~uno", "\t", "\u{1B}[201~"))
        // Con el menú de «@», «$» o «/» abierto elige y deja un espacio: el Tab siguiente sí lo manda.
        for text in ["mirá @check", "usá $revisar", "/model"] {
            #expect(leaves(text, "\t") && !leaves(text, "\t", "\t"), "\(text)")
        }
        #expect(!leaves("mirá @check y arreglalo", "\t"))
        #expect(!leaves("escribile a ana@example.com", "\t") && !leaves("mirá src/check", "\t"))
        #expect(!leaves("mirá @check", "\u{17}", "\u{17}"))
    }

    @Test("Las letras con las que recorrés y cerrás la charla entera (⌃T, ⌃O) no son texto; lo que ya habías escrito sigue")
    func reading() {
        func leavesLetter(_ sends: String...) -> Bool {
            var draft = PromptDraft()
            for send in sends { draft.type(Array(send.utf8)[...], tabSends: true) }
            return draft.hasAnyLetter
        }
        for open in ["\u{14}", "\u{0F}", "\u{1B}[116;5u"] {
            #expect(!leavesLetter(open, "q") && !leavesLetter(open, "\u{1B}[116;5:3u", "j", "j", " ", "k", "\u{04}", "\u{1B}[B", "q"))
            #expect(!leavesLetter(open, "j", open))
            #expect(leavesLetter("no borres", open, "j", "q") && leavesLetter("no borres", open, "\t", "q"))
            // Cerrada, o si no se había abierto, lo que escribas cuenta desde la primera letra que no es de ahí.
            #expect(leavesLetter(open, "q", "q") && leavesLetter(open, open, "k"))
            #expect(leavesLetter(open, "n", "o") && leavesLetter(open, "\u{1B}", "q", "u", "e"))
        }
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
