import Foundation

/// El aviso anónimo de uso (en `docs/README.es.md`, «Datos»): estos cuatro datos y nada más.
public struct UsagePing: Equatable, Sendable {
    /// Al azar: no sale de la Mac, ni de la cuenta de Apple, ni de nada que identifique a la persona.
    public let id: UUID
    public let version: String
    public let macOS: String
    public let chip: String

    public init(id: UUID, version: String, macOS: String = UsagePing.currentMacOS, chip: String = UsagePing.currentChip) {
        self.id = id
        self.version = version
        self.macOS = macOS
        self.chip = chip
    }

    /// Sin el tercer número: para saber qué versiones hay que soportar alcanza.
    public static var currentMacOS: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion)"
    }

    public static var currentChip: String {
        #if arch(arm64)
        "arm64"
        #else
        "x86_64"
        #endif
    }

    /// Las cabeceras que macOS agrega solo (idioma, versión del sistema) van fijas: no cuentan nada de más.
    public func request(to endpoint: URL) -> URLRequest {
        var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) ?? URLComponents()
        parts.queryItems = [URLQueryItem(name: "id", value: id.uuidString.lowercased()), URLQueryItem(name: "v", value: version),
                            URLQueryItem(name: "macos", value: macOS), URLQueryItem(name: "chip", value: chip)]
        var request = URLRequest(url: parts.url ?? endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.setValue("Havebee/\(version)", forHTTPHeaderField: "User-Agent")
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        return request
    }

    /// El día con el que cuenta el servidor, que resume en horario UTC.
    public static func day(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
