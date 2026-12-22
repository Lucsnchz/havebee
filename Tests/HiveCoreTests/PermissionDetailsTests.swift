import Foundation
import Testing
@testable import HiveCore

@Suite("Permisos: el pedido entero, tal cual es")
struct PermissionDetailsTests {
    func details(_ tool: String, _ input: JSONValue, _ extra: [String: JSONValue] = [:]) -> PermissionDetails? {
        PermissionDetails(payload: .object(["tool_name": .string(tool), "tool_input": input, "cwd": "/code/app"].merging(extra) { $1 }),
                          directory: "/code/app")
    }

    @Test("Un comando va entero, con sus saltos de línea, y después todo lo que lo acompaña")
    func bash() throws {
        let command = "cd app && npm test\nrm -rf storage/logs/*  # " + String(repeating: "x", count: 900)
        let request = try #require(details("Bash", ["command": .string(command), "description": "Corre los tests", "timeout": .number(120_000),
                                                    "dangerouslyDisableSandbox": true]))
        #expect(request.title == "Pide permiso para correr un comando")
        #expect(request.parts.map(\.label) == [nil, "Sin las restricciones de Claude (sandbox)", "timeout", "Según Claude"])
        #expect(request.parts.map(\.text) == [command, "sí", "120000", "Corre los tests"])
        #expect(request.parts[0].lines.count == 2)
        #expect(request.fits)
    }

    @Test("Un cambio dice el archivo, qué saca y qué pone")
    func edit() throws {
        let request = try #require(details("Edit", ["file_path": "/code/app/a.php", "old_string": "a", "new_string": "b", "replace_all": true]))
        #expect(request.title == "Pide permiso para editar un archivo")
        #expect(request.parts.map(\.label) == ["Archivo", "En todo el archivo", "Saca", "Pone"])
        #expect(request.parts[0].text == "/code/app/a.php")
    }

    @Test("Lo que no se conoce se muestra igual: ningún campo queda afuera")
    func unknown() throws {
        let request = try #require(details("mcp__tienda__borrar", ["id": .number(7), "opciones": ["fuerza": true], "command": "x"]))
        #expect(request.title == "Pide permiso para usar borrar (MCP tienda)")
        #expect(request.parts.map(\.label) == [nil, "id", "opciones"])
        #expect(request.parts[2].text.contains("\"fuerza\" : true"))
        #expect(try #require(details("Otra", [:])).parts.map(\.text) == ["No dice nada más."])
        #expect(try #require(details("Otra", [:])).title == "Pide permiso para usar Otra")
    }

    @Test("Dice si es en otra carpeta o si lo pide un subagente")
    func context() throws {
        let request = try #require(details("Bash", ["command": "ls"], ["cwd": "/etc", "agent_id": "a1", "agent_type": "Explore"]))
        #expect(request.parts.suffix(2).map(\.label) == ["En otra carpeta", "Lo pide"])
        #expect(request.parts.suffix(2).map(\.text) == ["/etc", "Un subagente: Explore"])
    }

    @Test("Las preguntas, los planes y un modo que nunca pregunta no se contestan desde ahí")
    func notATool() {
        #expect(details("AskUserQuestion", ["questions": []]) == nil)
        #expect(details("ExitPlanMode", ["plan": "x"]) == nil)
        #expect(details("Bash", ["command": "ls"], ["permission_mode": "dontAsk"]) == nil)
        #expect(details("", ["command": "ls"]) == nil)
        #expect(PermissionDetails(payload: ["tool_name": "Bash"], directory: "/") == nil)
    }

    @Test("Un texto que se vería distinto de lo que corre queda a la vista", arguments: [
        ("ls \u{202E}txt.exe", "ls \\u{202E}txt.exe"), ("a\u{200B}b", "a\\u{200B}b"), ("a\u{00A0}b", "a\\u{A0}b"), ("a\rb", "a\\u{D}b"),
        ("\u{1B}[2Kls", "\\u{1B}[2Kls"), ("a\u{2028}b", "a\\u{2028}b"), ("a\u{3164}b", "a\\u{3164}b"), ("a\u{2800}b", "a\\u{2800}b"),
        ("rm -rf build\u{FFFC}cache", "rm -rf build\\u{FFFC}cache"),
        ("rm א", "rm \\u{5D0}"), ("a\tb", "a    b"), ("ñandú ✅ ⚠️ 日本", "ñandú ✅ ⚠️ 日本"), ("a\u{0301}\u{0301}\u{0301}", "a\u{0301}\u{0301}\\u{301}"),
    ])
    func hidden(_ raw: String, _ shown: String) throws {
        #expect(try #require(details("Bash", ["command": .string(raw)])).parts[0].text == shown)
        // También en los nombres.
        #expect(try #require(details("X" + raw, ["b" + raw: "c"])).parts[0].label == "b" + shown)
    }

    @Test("Lo muy largo, lo de muchos renglones y un número que se leería redondeado se contestan en la terminal")
    func tooLong() throws {
        #expect(try #require(details("Bash", ["command": .string(String(repeating: "x", count: 9_900))])).fits)
        #expect(try !#require(details("Bash", ["command": .string(String(repeating: "x", count: 10_100))])).fits)
        #expect(try !#require(details("Bash", ["command": .string(String(repeating: "\n", count: 500) + "rm -rf ~")])).fits)
        #expect(try !#require(details("mcp__a__b", ["ids": [.number(Double(12_345_678_901_234_567 as Int))]])).fits)
    }

    @Test("Cuenta como visto solo cuando todo estuvo a la vista, también si se llegó al final de un salto")
    func seen() {
        var seen = SeenRanges()
        seen.show(0...180, of: 600)
        seen.show(420...600, of: 600)
        #expect(!seen.isComplete)
        seen.show(170...350, of: 600)
        #expect(!seen.isComplete)
        seen.show(340...425, of: 600)
        #expect(seen.isComplete)
        // Lo que ya leíste no hay que leerlo de nuevo porque cambie el ancho.
        seen.show(0...10, of: 900)
        #expect(seen.isComplete)

        var narrower = SeenRanges()
        narrower.show(0...180, of: 300)
        narrower.show(180...240, of: 480)
        #expect(!narrower.isComplete)
        narrower.show(0...480, of: 480)
        #expect(narrower.isComplete)
        var short = SeenRanges()
        short.show(0...0, of: 0)
        #expect(!short.isComplete)
        short.show(0...40, of: 40)
        #expect(short.isComplete)
    }
}
