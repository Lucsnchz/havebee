import Foundation

/// Quién tiene una sesión de la cuenta y si otra computadora la pidió (`docs/protocolo-cuenta.md`, 5.8).
/// Se reemplaza entero con la versión del servidor: si dos lo cambian a la vez, gana una sola.
public struct SessionLease: Codable, Equatable, Sendable {
    /// La computadora que la tiene (su id de dispositivo).
    public var holder: String
    /// «Seguir acá»: la computadora que la pidió, y cuándo (milisegundos desde 1970).
    public var request: String?
    public var requestedAt: Int64?
    /// El paquete con la sesión, para que la instale `holder`.
    public var transfer: String?
    /// La que la tenía antes.
    public var previous: String?
    /// «Seguir igual»: se la llevó sin esperar a `previous`.
    public var forced: Bool?
    /// La que la tenía no pudo mandarla.
    public var error: String?

    /// Un pedido sin respuesta en este tiempo ya no corta la sesión (la otra estuvo apagada).
    public static let requestLifetime: TimeInterval = 15 * 60
    /// Cuánto puede adelantar el reloj de la que pide: con una hora más adelantada, el pedido no vencería nunca.
    static let clockDrift: TimeInterval = 5 * 60

    public init(holder: String, request: String? = nil, requestedAt: Int64? = nil, transfer: String? = nil,
                previous: String? = nil, forced: Bool? = nil, error: String? = nil) {
        self.holder = holder
        self.request = request
        self.requestedAt = requestedAt
        self.transfer = transfer
        self.previous = previous
        self.forced = forced
        self.error = error
    }

    /// La computadora que la está pidiendo, si el pedido sigue en pie.
    public func pendingRequest(now: Date) -> String? {
        guard let request, request != holder, transfer == nil, let requestedAt else { return nil }
        let age = now.timeIntervalSince1970 - Double(requestedAt) / 1000
        return age > -Self.clockDrift && age < Self.requestLifetime ? request : nil
    }

    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }

    public static func decode(_ data: Data) -> SessionLease? { try? JSONDecoder().decode(SessionLease.self, from: data) }
}

/// El paquete de la pieza A como un solo objeto `transfer`: los archivos de la carpeta uno detrás del otro,
/// y la lista (ruta y tamaño) para separarlos, que viaja en la meta cifrada del head.
public enum TransferPackage {
    struct Entry: Codable {
        var path: String
        var size: Int
    }

    public static func pack(_ folder: URL) throws -> (content: Data, list: String) {
        let fm = FileManager.default
        let base = folder.standardizedFileURL.path
        var entries: [Entry] = []
        var content = Data()
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw HandoffError(String(localized: "No encontré el paquete."))
        }
        var files: [(URL, String)] = []
        for case let file as URL in walker {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let path = file.standardizedFileURL.path
            guard path.hasPrefix(base + "/") else { continue }
            files.append((file, String(path.dropFirst(base.count + 1))))
        }
        for (file, relative) in files.sorted(by: { $0.1 < $1.1 }) {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            entries.append(Entry(path: relative, size: data.count))
            content.append(data)
        }
        let list = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        return (content, list)
    }

    /// Lo vuelve a armar en `folder`. Una ruta que se sale de la carpeta, o tamaños que no suman, no se aceptan.
    public static func unpack(_ content: Data, list: String, into folder: URL) throws {
        guard let entries = try? JSONDecoder().decode([Entry].self, from: Data(list.utf8)), entries.count <= 10_000 else {
            throw HandoffError(String(localized: "El paquete no es válido."))
        }
        // Todo se revisa antes de escribir: cada tamaño contra lo que queda (sin sumas que desborden) y cada ruta.
        var remaining = content.count
        for entry in entries {
            guard entry.size >= 0, entry.size <= remaining else { throw HandoffError(String(localized: "El paquete llegó incompleto.")) }
            guard Handoff.isSafeRelativePath(entry.path) else { throw HandoffError(String(localized: "El paquete no es válido.")) }
            remaining -= entry.size
        }
        guard remaining == 0 else { throw HandoffError(String(localized: "El paquete llegó incompleto.")) }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var offset = content.startIndex
        for entry in entries {
            let file = try Handoff.inside(folder, entry.path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content[offset..<(offset + entry.size)].write(to: file)
            offset += entry.size
        }
    }
}
