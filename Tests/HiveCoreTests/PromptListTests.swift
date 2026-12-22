import Foundation
import Testing
@testable import HiveCore

@Suite("Tus pedidos del historial")
struct PromptListTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Argentina/Buenos_Aires")!
        return calendar
    }()

    @Test("Solo lo que escribiste vos, lo más nuevo primero y separado por día")
    func days() {
        let now = Date(timeIntervalSince1970: 1_790_942_400)
        func entry(_ hoursAgo: Double, _ role: HistoryEntry.Role, _ text: String) -> HistoryEntry {
            HistoryEntry(date: now.addingTimeInterval(-hoursAgo * 3600), role: role, text: text)
        }
        let first = entry(26, .user, "Agregá la tabla de pedidos")
        let second = entry(2, .user, "Validá el stock")
        let third = entry(1, .user, "Corré los tests")
        let list = PromptList([first, entry(25.9, .assistant, "Listo"), entry(25, .marker, "/clear"), second,
                               entry(1.5, .system, "<task-notification>Terminó</task-notification>"), third],
                              now: now, calendar: calendar)
        #expect(list.days.map(\.label) == ["Hoy", "Ayer"])
        #expect(list.days.map { $0.prompts.map(\.id) } == [[third.id, second.id], [first.id]])
        #expect(list.days[0].prompts[0].line == "Corré los tests")
        #expect(list.days[0].prompts[0].date == third.date)
        #expect(PromptList([entry(1, .assistant, "Hola")]).days.isEmpty)
    }

    @Test("Una línea por pedido: sin saltos, sin Markdown y cortada en una palabra")
    func line() {
        #expect(PromptList.line("## Checkout\n\n- validá el **stock**\n- corré `php artisan test`")
            == "Checkout: • validá el stock • corré php artisan test")
        #expect(PromptList.line("Revisá la validación del formulario de compra y decime si falta algún caso de borde")
            == "Revisá la validación del formulario de compra y decime si…")
        #expect(PromptList.line(String(repeating: "a", count: 80)) == String(repeating: "a", count: 60) + "…")
        #expect(PromptList.line("[Image #1]") == "Imagen adjunta")
        #expect(PromptList.line("/compact") == "/compact")
    }

    @Test("Un pedido con un registro enorme pegado no cuesta más que uno común")
    func long() {
        let log = String(repeating: "- [2026-12-22 10:04:11] **error** en `php artisan test`: no encontré la tabla\n", count: 1_500)
        let entries = (0..<200).map { HistoryEntry(date: Date(timeIntervalSince1970: Double($0)), role: .user, text: "Mirá esto:\n\(log)") }
        var list = PromptList([])
        // Limpiar el texto entero lleva varios segundos.
        #expect(ContinuousClock().measure { list = PromptList(entries) } < .seconds(1.5))
        #expect(list.days.flatMap(\.prompts).count == 200)
        #expect(list.days[0].prompts[0].line == "Mirá esto: • [2026-12-22 10:04:11] error en php artisan…")
        // Las imágenes de Codex traen su ruta, que es larga: ninguna queda a la vista por la mitad.
        let images = (1...12).map { "<image name=[Image #\($0)] path=\"/var/folders/\(String(repeating: "x", count: 90))/captura-\($0).png\">\n</image>\n" }
        let line = PromptList.line(images.joined() + "Que quede así")
        #expect(line.hasPrefix("Imagen adjunta") && line.hasSuffix("…") && !line.contains("<"))
    }
}
