import Foundation
import Testing
@testable import HiveCore

@Suite("Comentarios sobre un diff")
struct DiffCommentTests {
    let diff = GitParsing.diff("""
    diff --git a/app/Order.php b/app/Order.php
    @@ -10,4 +10,5 @@ class Order
     function total()
    -    return $a;
    +    $b = $a * 2;
    +    return $b;
     }
    @@ -40,3 +41,2 @@
     uno
    -dos
     tres
    \\ No newline at end of file

    """)

    func comment(_ from: Int, _ to: Int? = nil, path: String = "app/Order.php", staged: Bool = false, note: String = "Revisalo") -> DiffComment {
        DiffComment(path: path, staged: staged, lines: diff.lines(from: from, to: to ?? from), note: note)
    }

    @Test("Una línea, un rango para cualquier lado y sin salir de su parte del diff")
    func picking() {
        #expect(diff.lines(from: 1, to: 1).map(\.id) == [1])
        #expect(diff.lines(from: 1, to: 3).map(\.id) == [1, 2, 3])
        #expect(diff.lines(from: 3, to: 1).map(\.id) == [1, 2, 3])
        // Entre las líneas 14 y 41 falta un pedazo del archivo.
        #expect(diff.lines(from: 4, to: 8).map(\.id) == [4, 5])
        #expect(diff.lines(from: 8, to: 2).map(\.id) == [7, 8])
        #expect(diff.lines(from: 9, to: 900).map(\.id) == [9])
        #expect(diff.lines(from: 0, to: 3).isEmpty && diff.lines(from: 6, to: 6).isEmpty && diff.lines(from: 10, to: 10).isEmpty)
        #expect(diff.lines(from: -1, to: 3).isEmpty && diff.lines(from: 99, to: 3).isEmpty)
    }

    @Test("Dice el número que tiene hoy en el archivo; una borrada, el que tenía")
    func places() {
        #expect(comment(3).place == "línea 11")
        #expect(comment(1, 4).place == "líneas 10 a 12")
        #expect(comment(2).place == "línea 11, borrada")
        #expect(comment(2, 3).place == "línea 11")
        #expect(DiffComment.place([]) == "sin número de línea")
    }

    @Test("Varios comentarios de varios archivos van en un solo mensaje, con archivo, línea y código")
    func message() {
        let text = DiffCommentMessage.text([comment(8, note: "¿Por qué lo borraste?"), comment(3, path: "routes/web.php", note: "Falta el middleware"),
                                            comment(2, 4, note: "  Usá el helper\ny agregá un test \n")])
        #expect(text == """
        3 comentarios sobre los cambios:

        1. app/Order.php, líneas 11 a 12:
        ```diff
        -    return $a;
        +    $b = $a * 2;
        +    return $b;
        ```
        Usá el helper
        y agregá un test

        2. app/Order.php, línea 41, borrada:
        ```diff
        -dos
        ```
        ¿Por qué lo borraste?

        3. routes/web.php, línea 11:
        ```diff
        +    $b = $a * 2;
        ```
        Falta el middleware
        """)
        #expect(DiffCommentMessage.text([comment(1)]).hasPrefix("Un comentario sobre los cambios:\n\napp/Order.php, línea 10:\n"))
    }

    @Test("Sobre la parte preparada lo aclara: sus números son los de git, no los del archivo como está ahora")
    func staged() {
        let text = DiffCommentMessage.text([comment(3, staged: true, note: "Sacalo"), comment(8, staged: true, note: "Volvelo a poner"), comment(4, note: "Bien")])
        #expect(text.contains("1. app/Order.php, línea 11 (parte preparada con git add):\n"))
        #expect(text.contains("2. app/Order.php, línea 41, borrada (parte preparada con git add):\n"))
        #expect(text.contains("3. app/Order.php, línea 12:\n"))
    }

    @Test("Un rango enorme o una línea minificada se recortan, y el código con ``` no rompe el mensaje")
    func snippets() {
        let many = (1...50).map { DiffLine(id: $0, kind: .added, oldNumber: nil, newNumber: $0, text: "fila \($0)") }
        let long = DiffCommentMessage.text([DiffComment(path: "a", staged: false, lines: many, note: "x")])
        #expect(long.contains("+fila 30\n… (20 líneas más)\n```") && !long.contains("fila 31"))
        #expect(long.contains("líneas 1 a 50"))
        let wide = DiffLine(id: 1, kind: .context, oldNumber: 1, newNumber: 1, text: String(repeating: "x", count: 90_000))
        #expect(DiffCommentMessage.text([DiffComment(path: "a.js", staged: false, lines: [wide], note: "x")]).count < 600)
        let fenced = DiffLine(id: 1, kind: .added, oldNumber: nil, newNumber: 1, text: "```php")
        #expect(DiffCommentMessage.text([DiffComment(path: "a.md", staged: false, lines: [fenced], note: "x")]).contains("````diff\n+```php\n````"))
    }

    @Test("Si el diff cambia, el comentario se queda con lo que viste y se sabe que ya no está")
    func anchors() {
        let range = comment(2, 4)
        #expect(DiffComment.anchor(of: range.lines, in: diff.lines) == 4)
        // Otra línea borrada más abajo: las tuyas siguen igual.
        let below = GitParsing.diff(diff.raw.replacingOccurrences(of: " tres", with: "-tres"))
        #expect(DiffComment.anchor(of: range.lines, in: below.lines) == 4)
        // El agente cambió una del medio, agregó algo arriba, o el archivo quedó sin cambios.
        let edited = GitParsing.diff(diff.raw.replacingOccurrences(of: "$a * 2", with: "$a * 3"))
        #expect(DiffComment.anchor(of: range.lines, in: edited.lines) == nil)
        let moved = GitParsing.diff(diff.raw.replacingOccurrences(of: "@@ -10,4 +10,5 @@", with: "@@ -10,4 +15,5 @@"))
        #expect(DiffComment.anchor(of: comment(3).lines, in: moved.lines) == nil)
        #expect(DiffComment.anchor(of: range.lines, in: []) == nil)
        #expect(range.place == "líneas 11 a 12" && range.lines.map(\.text) == ["    return $a;", "    $b = $a * 2;", "    return $b;"])
        // Una parte nueva antes corre la posición, no los números.
        let shifted = GitParsing.diff(diff.raw.replacingOccurrences(of: "@@ -10,4", with: "@@ -1,1 +1,1 @@\n-x\n+y\n@@ -10,4"))
        #expect(DiffComment.anchor(of: range.lines, in: shifted.lines) == 7)
    }
}
