import Foundation

/// Los últimos bytes que imprimió un proceso, con un tope. Al pasar el doble del tope se copia el final
/// a un bloque nuevo: correr el inicio (`removeFirst` de `Data`) deja vivo todo lo anterior, y copiar
/// recién ahí evita hacerlo con cada tanda de salida.
public struct OutputTail: Sendable {
    public let limit: Int
    private var bytes: [UInt8] = []

    public init(limit: Int) { self.limit = limit }

    public mutating func append(_ slice: ArraySlice<UInt8>) {
        bytes.append(contentsOf: slice)
        if bytes.count > limit * 2 { bytes = Array(bytes.suffix(limit)) }
    }

    public mutating func clear() { bytes = [] }

    public var text: String { String(decoding: bytes.suffix(limit), as: UTF8.self) }

    /// Lo que ocupa en memoria (para las pruebas).
    var reservedBytes: Int { bytes.capacity }
}
