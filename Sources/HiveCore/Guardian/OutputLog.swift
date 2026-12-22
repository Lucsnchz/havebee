import Foundation

/// Lo último que salió de una terminal, para rearmarla cuando Havebee vuelve. Vive solo en memoria.
///
/// Cada byte tiene su lugar desde que se abrió la terminal, así quien lee sabe por dónde iba. Los cambios de tamaño
/// quedan anotados en su lugar: lo que un programa dibujó para 80 columnas no se entiende a 120.
public struct OutputLog: Sendable {
    public struct Resize: Equatable, Sendable {
        public let offset: Int
        public let size: TerminalSize
    }

    public let capacity: Int
    private var bytes: [UInt8] = []
    /// Dónde empieza lo guardado dentro de `bytes`: sacar del principio en cada lectura copiaría todo cada vez.
    private var head = 0
    /// El lugar del primer byte guardado.
    public private(set) var start = 0
    public var end: Int { start + bytes.count - head }
    /// Los tamaños desde `start`. El primero vale para lo que sigue, aunque se haya puesto antes.
    public private(set) var sizes: [Resize]
    private var modes = TerminalModes()

    public init(capacity: Int = 4 << 20, size: TerminalSize) {
        self.capacity = capacity
        sizes = [Resize(offset: 0, size: size)]
    }

    /// Ya no está desde el principio.
    public var isTrimmed: Bool { start > 0 }
    /// Cómo dejar la terminal antes de lo guardado.
    public var preamble: [UInt8] { isTrimmed ? modes.restoring : [] }
    public var size: TerminalSize { sizes[sizes.count - 1].size }

    /// `keeping`: alguien todavía no leyó desde ahí, así que no se tira.
    public mutating func append(_ new: UnsafeRawBufferPointer, keeping: Int = .max) {
        bytes.append(contentsOf: new)
        trim(keeping: keeping)
    }

    public mutating func append(_ new: [UInt8], keeping: Int = .max) {
        new.withUnsafeBytes { append($0, keeping: keeping) }
    }

    public mutating func resize(_ size: TerminalSize) {
        guard size != self.size else { return }
        if sizes[sizes.count - 1].offset == end, sizes.count > 1 { sizes.removeLast() }
        sizes.append(Resize(offset: end, size: size))
    }

    /// Lo guardado desde `offset`, hasta `limit` bytes.
    public func read(from offset: Int, limit: Int) -> ArraySlice<UInt8> {
        let from = head + max(offset, start) - start
        guard from < bytes.count else { return [] }
        return bytes[from..<min(from + limit, bytes.count)]
    }

    /// El próximo cambio de tamaño después de `offset`.
    public func nextResize(after offset: Int) -> Resize? {
        sizes.first { $0.offset > offset }
    }

    /// El tamaño que tenía al llegar a `offset`.
    public func size(at offset: Int) -> TerminalSize {
        (sizes.last { $0.offset <= offset } ?? sizes[0]).size
    }

    /// Tira lo más viejo, un octavo de más para no hacerlo en cada lectura. Corta al final de un renglón; si no
    /// hay ninguno cerca, entre dos caracteres: nunca en el medio de una secuencia.
    private mutating func trim(keeping: Int) {
        guard bytes.count - head > capacity else { return }
        let wanted = min(bytes.count - capacity + capacity / 8, head + max(0, min(keeping, end) - start))
        guard wanted > head else { return }
        let last = min(wanted + 64 << 10, head + max(0, min(keeping, end) - start))
        var cut: (index: Int, modes: TerminalModes)?
        var index = head
        var reading = modes
        while index < last {
            let byte = bytes[index]
            reading.read(byte)
            index += 1
            guard reading.isBetweenCharacters else { continue }
            if index >= wanted, byte == 0x0A {
                cut = (index, reading)
                break
            }
            // Por si no hay renglones: lo último que sirve antes de pasarse.
            if index >= wanted, cut == nil { cut = (index, reading) }
        }
        guard let cut else { return }
        modes = cut.modes
        start += cut.index - head
        head = cut.index
        let first = size(at: start)
        sizes = [Resize(offset: start, size: first)] + sizes.filter { $0.offset > start }
        if head > capacity / 2 {
            bytes.removeFirst(head)
            head = 0
        }
    }
}

public struct TerminalSize: Codable, Equatable, Sendable {
    public var columns: UInt16
    public var rows: UInt16

    public init(columns: UInt16, rows: UInt16) {
        self.columns = columns
        self.rows = rows
    }
}
