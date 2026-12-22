import Foundation
import Testing
@testable import HiveCore

@Suite("Aviso anónimo de uso")
struct UsagePingTests {
    private let id = UUID(uuidString: "3F2504E0-4F89-41D3-9A0C-0305E82C3301")!

    @Test("Manda cuatro datos y nada más: ni en la dirección, ni en las cabeceras, ni en el cuerpo")
    func fourThings() throws {
        let ping = UsagePing(id: id, version: "0.2.0", macOS: "27.0", chip: "arm64")
        let request = ping.request(to: URL(string: "https://havebee.com/downloads/ping")!)
        #expect(request.url?.absoluteString
            == "https://havebee.com/downloads/ping?id=3f2504e0-4f89-41d3-9a0c-0305e82c3301&v=0.2.0&macos=27.0&chip=arm64")
        #expect(request.httpMethod == "GET" && request.httpBody == nil && !request.httpShouldHandleCookies)
        // macOS completaría estas dos con su versión y tu idioma.
        #expect(request.allHTTPHeaderFields == ["User-Agent": "Havebee/0.2.0", "Accept-Language": "*"])
    }

    @Test("Lo que dice de esta Mac: versión con dos números y el tipo de procesador")
    func thisMac() throws {
        let ping = UsagePing(id: id, version: "0.2.0")
        #expect(ping.macOS.wholeMatch(of: /[0-9]+\.[0-9]+/) != nil)
        #expect(["arm64", "x86_64"].contains(ping.chip))
    }

    @Test("El día es el del servidor (UTC), no el de tu ciudad")
    func utcDay() {
        // 21/12/2026 a las 21:30 en Buenos Aires.
        let night = Date(timeIntervalSince1970: 1_797_899_400)
        #expect(UsagePing.day(night) == "2026-12-22")
        #expect(UsagePing.day(night.addingTimeInterval(-3600)) == "2026-12-21")
    }
}
