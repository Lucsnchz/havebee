import Foundation
import Testing
@testable import HiveCore

@Suite("Modelo, esfuerzo, contexto y líneas de una sesión")
struct SessionUsageTextTests {
    private func read(_ json: String) throws -> UsageSnapshot? {
        UsageReader.claudeSnapshot(try #require(JSONValue.parse(json)), updatedAt: .reference)
    }

    @Test("Con todo lo que entrega Claude, y sin los dólares")
    func full() throws {
        let usage = try read(#"{"model":{"id":"claude-sonnet-5-6","display_name":"Sonnet 5.6"},"effort":{"level":"medium"},"cost":{"total_cost_usd":4.56,"total_lines_added":120,"total_lines_removed":30},"context_window":{"used_percentage":61.7}}"#)
        let text = try #require(SessionUsageText(usage))
        #expect(text.parts() == ("Sonnet 5.6 medio", "contexto 62 %", "+120 −30"))
        #expect(text.parts(short: true) == ("Sonnet 5.6", "contexto 62 %", "+120 −30"))
        #expect(text.spoken == "Sonnet 5.6, esfuerzo medio, 62 % del contexto ocupado, 120 líneas agregadas y 30 sacadas")
    }

    @Test("Lo que falta no se muestra: recién abierta, un modelo sin esfuerzo, sin cambios en archivos")
    func missing() throws {
        let fresh = try #require(SessionUsageText(try read(#"{"model":{"display_name":"Opus 5.6 (1M context)"},"cost":{"total_lines_added":0,"total_lines_removed":0},"context_window":{"used_percentage":null}}"#)))
        #expect(fresh.parts() == ("Opus 5.6", nil, nil))
        #expect(fresh.spoken == "Opus 5.6")
        let lines = try #require(SessionUsageText(try read(#"{"cost":{"total_lines_added":1}}"#)))
        #expect(lines.parts() == (nil, nil, "+1 −0"))
        #expect(lines.spoken == "1 línea agregada y 0 sacadas")
        // Codex informa el contexto.
        let codex = UsageSnapshot(agent: .codex, contextPercent: 20, limits: [], updatedAt: .reference)
        #expect(SessionUsageText(codex)?.parts().context == "Contexto 20 %")
        #expect(SessionUsageText(try read(#"{"effort":{"level":"high"}}"#))?.parts(short: true).agent == "Esfuerzo alto")
        // Solo los límites de la cuenta: de la sesión no hay nada para decir.
        #expect(SessionUsageText(try read(#"{"rate_limits":{"five_hour":{"used_percentage":23}}}"#)) == nil)
        #expect(SessionUsageText(nil) == nil)
        #expect(try read(#"{"cost":{"total_cost_usd":4.56}}"#) == nil)
    }

    @Test("Los esfuerzos en castellano; uno que Havebee no conoce, como lo llama Claude")
    func efforts() {
        #expect(["low", "medium", "high", "xhigh", "max", "ultra", ""].map(SessionUsageText.effortName)
                == ["bajo", "medio", "alto", "muy alto", "máximo", "ultra", nil])
    }

    @Test("Un número imposible no cuenta")
    func garbage() throws {
        #expect(try read(#"{"cost":{"total_lines_added":1e300,"total_lines_removed":-4}}"#) == nil)
        #expect(try read(#"{"model":"opus","effort":"high","cost":3}"#) == nil)
    }
}
