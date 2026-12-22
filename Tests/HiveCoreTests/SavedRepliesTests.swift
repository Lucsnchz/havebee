import HiveCore
import Testing

@Suite("Respuestas guardadas")
struct SavedRepliesTests {
    @Test("Arranca con algunas; si las borrás todas, queda vacía")
    func starters() {
        var replies = SavedReplies(saved: nil)
        #expect(replies.items == SavedReplies.starters && replies.items.first == "Dale, seguí.")
        for item in replies.items { replies.remove(item) }
        #expect(replies.items.isEmpty)
        #expect(SavedReplies(saved: []).items.isEmpty)
        #expect(SavedReplies(saved: ["Una"]).items == ["Una"])
    }

    @Test("Guardar: primera, sin espacios de más, y nunca repetida ni vacía")
    func add() {
        var replies = SavedReplies(saved: ["Dale, seguí."])
        replies.add("  Probalo en iPhone\n")
        #expect(replies.items == ["Probalo en iPhone", "Dale, seguí."])
        #expect(!replies.canAdd("dale, segui.") && !replies.canAdd(" \n") && replies.canAdd("Otra"))
        replies.add("PROBALO en iphone")
        replies.add("")
        #expect(replies.items.count == 2)
    }

    @Test("Elegir una no pisa lo que ya escribiste")
    func insert() {
        #expect(SavedReplies.insert("Dale", into: " \n") == "Dale")
        #expect(SavedReplies.insert("Dale", into: "Primero arreglá el login ") == "Primero arreglá el login\nDale")
    }
}
