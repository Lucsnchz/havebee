import Compression
import Foundation

/// Copia archivos al paquete comprimidos (LZFSE) y de vuelta, por partes: una conversación larga pesa
/// cientos de MB y comprimida viaja en una fracción.
enum HandoffFiles {
    static let chunkSize = 1 << 20

    /// Comprime `source` en `destination`. Devuelve el tamaño escrito.
    @discardableResult
    static func pack(_ source: URL, to destination: URL) throws -> Int64 {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.createFile(atPath: destination.path, contents: nil) else {
            throw HandoffError(String(localized: "No pude crear \(destination.lastPathComponent)."))
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let filter = try OutputFilter(.compress, using: .lzfse) { data in
            if let data { try output.write(contentsOf: data) }
        }
        while let data = try input.read(upToCount: chunkSize), !data.isEmpty {
            try filter.write(data)
        }
        try filter.finalize()
        return Int64(try output.offset())
    }

    /// Descomprime `source` en `destination`, cambiando lo que diga `replacements` (ver `directoryRewrite`).
    /// Escribe al lado y recién al final reemplaza: nunca queda un archivo a medias.
    static func unpack(_ source: URL, to destination: URL, replacements: [(Data, Data)] = []) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).havebee-\(UUID().uuidString)")
        guard fm.createFile(atPath: temporary.path, contents: nil) else {
            throw HandoffError(String(localized: "No pude escribir en \(destination.deletingLastPathComponent().path)."))
        }
        do {
            let output = try FileHandle(forWritingTo: temporary)
            let writer = LineRewriter(output: output, replacements: replacements)
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let filter = try OutputFilter(.decompress, using: .lzfse) { data in
                if let data { try writer.write(data) }
            }
            while let data = try input.read(upToCount: chunkSize), !data.isEmpty {
                try filter.write(data)
            }
            try filter.finalize()
            try writer.finish()
            try output.close()
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try fm.moveItem(at: temporary, to: destination)
            }
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
    }

    /// Los reemplazos para que la conversación diga la carpeta de esta Mac en `"cwd"`: la exacta y lo
    /// que está adentro, sin tocar otra que solo empiece igual ("/tienda" no cambia "/tienda-2").
    static func directoryRewrite(from source: String, to target: String) -> [(Data, Data)] {
        guard source != target, !source.isEmpty else { return [] }
        func escaped(_ path: String) -> String {
            path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }
        var pairs: [(Data, Data)] = []
        for key in [#""cwd":""#, #""cwd": ""#] {
            for end in ["\"", "/"] {
                pairs.append((Data((key + escaped(source) + end).utf8), Data((key + escaped(target) + end).utf8)))
            }
        }
        return pairs
    }

    static func replace(_ data: Data, _ pairs: [(Data, Data)]) -> Data {
        var result = data
        for (from, to) in pairs where !from.isEmpty {
            guard result.range(of: from) != nil else { continue }
            var output = Data()
            output.reserveCapacity(result.count)
            var start = result.startIndex
            while let match = result.range(of: from, in: start..<result.endIndex) {
                output.append(result[start..<match.lowerBound])
                output.append(to)
                start = match.upperBound
            }
            output.append(result[start..<result.endIndex])
            result = output
        }
        return result
    }
}

/// Escribe lo descomprimido de a líneas completas, con los reemplazos: un texto a reemplazar nunca
/// tiene saltos de línea, así que no queda partido entre dos pedazos.
private final class LineRewriter {
    private let output: FileHandle
    private let replacements: [(Data, Data)]
    private var carry = Data()

    init(output: FileHandle, replacements: [(Data, Data)]) {
        self.output = output
        self.replacements = replacements
    }

    func write(_ data: Data) throws {
        guard !replacements.isEmpty else {
            try output.write(contentsOf: data)
            return
        }
        carry.append(data)
        guard let newline = carry.lastIndex(of: 10) else { return }
        let complete = carry[carry.startIndex...newline]
        try output.write(contentsOf: HandoffFiles.replace(Data(complete), replacements))
        carry = Data(carry[carry.index(after: newline)...])
    }

    func finish() throws {
        guard !carry.isEmpty else { return }
        try output.write(contentsOf: HandoffFiles.replace(carry, replacements))
        carry = Data()
    }
}
