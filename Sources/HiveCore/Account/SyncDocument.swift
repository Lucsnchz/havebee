import Foundation

/// Cuándo cambió un campo: la hora en milisegundos, un contador y la computadora (un reloj lógico
/// híbrido). Ordena los cambios de todas las computadoras aunque sus relojes no coincidan del todo.
public struct SyncStamp: Codable, Hashable, Comparable, Sendable {
    public let time: Int64
    public let counter: UInt32
    public let device: String

    public init(time: Int64, counter: UInt32, device: String) {
        self.time = time
        self.counter = counter
        self.device = device
    }

    public static func < (a: SyncStamp, b: SyncStamp) -> Bool {
        (a.time, a.counter, a.device) < (b.time, b.counter, b.device)
    }
}

/// Da relojes que siempre suben: más que el anterior de esta computadora y más que cualquiera que llegó
/// de otra, salvo los que vienen de un reloj adelantado más de un día (esos no arrastran al de acá).
public struct SyncClock: Sendable {
    public let device: String
    public private(set) var last: (time: Int64, counter: UInt32)?
    static let maxDrift: Int64 = 86_400_000

    public init(device: String, last: (time: Int64, counter: UInt32)? = nil) {
        self.device = device
        self.last = last
    }

    public mutating func tick(now: Date) -> SyncStamp {
        let wall = Self.millis(now)
        let next: (Int64, UInt32) = if let last, last.time >= wall { (last.time, last.counter &+ 1) } else { (wall, 0) }
        last = next
        return SyncStamp(time: next.0, counter: next.1, device: device)
    }

    public mutating func observe(_ stamp: SyncStamp, now: Date) {
        guard stamp.time <= Self.millis(now) + Self.maxDrift else { return }
        if let last, (last.time, last.counter) >= (stamp.time, stamp.counter) { return }
        last = (stamp.time, stamp.counter)
    }

    public mutating func observe(_ document: SyncDocument, now: Date) {
        for field in document.fields.values { observe(field.at, now: now) }
    }

    static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded(.down)) }
}

/// Un documento que se junta campo por campo: en cada uno queda el cambio más nuevo (sección 4.3 de
/// `docs/specs/sincronizacion.md`). Las cosas que se borran quedan como un campo `…/removed` = true.
public struct SyncDocument: Codable, Equatable, Sendable {
    public struct Field: Codable, Equatable, Sendable {
        public var value: JSONValue
        public var at: SyncStamp

        public init(value: JSONValue, at: SyncStamp) {
            self.value = value
            self.at = at
        }
    }

    public var format = 1
    public var fields: [String: Field]

    public init(fields: [String: Field] = [:]) {
        self.fields = fields
    }

    public var values: [String: JSONValue] { fields.mapValues(\.value) }

    /// Saca campos sin dejar marca: vuelven tal cual si se junta con un documento que los tiene.
    public mutating func removeFields(where matches: (String) -> Bool) {
        fields = fields.filter { !matches($0.key) }
    }

    /// Junta los dos: en cada campo, el del reloj más alto. Con `now`, los campos de `other` con una hora
    /// más adelantada que el margen permitido (`SyncClock.maxDrift`) no entran: si no, le ganarían para
    /// siempre a cualquier cambio (`docs/specs/seguridad-cuenta.md`, A6). Si era un reloj adelantado de
    /// verdad, entran solos cuando llega esa hora.
    public func merged(with other: SyncDocument, now: Date? = nil) -> SyncDocument {
        var result = self
        let limit = now.map { SyncClock.millis($0) + SyncClock.maxDrift }
        for (key, theirs) in other.fields {
            if let limit, theirs.at.time > limit { continue }
            guard let mine = result.fields[key] else {
                result.fields[key] = theirs
                continue
            }
            if theirs.at > mine.at || (theirs.at == mine.at && Self.order(theirs.value) > Self.order(mine.value)) {
                result.fields[key] = theirs
            }
        }
        return result
    }

    /// Los campos de `values` que son distintos pasan con un reloj nuevo. Los que no están en `values`
    /// quedan como estaban: borrar es escribir `…/removed`. `once(campo, valor actual)`: si ya tiene
    /// valor, no se pisa (los que dependen de cada computadora, como la carpeta de un worktree).
    @discardableResult
    public mutating func set(_ values: [String: JSONValue], clock: inout SyncClock, now: Date,
                             once: (String, JSONValue) -> Bool = { _, _ in false }) -> Bool {
        var changed = false
        for key in values.keys.sorted() {
            guard let value = values[key] else { continue }
            if let current = fields[key], current.value == value || once(key, current.value) { continue }
            fields[key] = Field(value: value, at: clock.tick(now: now))
            changed = true
        }
        return changed
    }

    /// Saca lo borrado hace más de 90 días: todos los campos de esa cosa (`prefijo/id/…`).
    public mutating func compact(now: Date, age: TimeInterval = 90 * 86_400) {
        let limit = SyncClock.millis(now.addingTimeInterval(-age))
        let gone = fields.filter { $0.key.hasSuffix("/removed") && $0.value.value == .bool(true) && $0.value.at.time < limit }
            .map { String($0.key.dropLast("removed".count)) }
        guard !gone.isEmpty else { return }
        fields = fields.filter { key, _ in !gone.contains { key.hasPrefix($0) } }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> SyncDocument {
        try JSONDecoder().decode(SyncDocument.self, from: data)
    }

    /// Para desempatar dos valores distintos con el mismo reloj (no debería pasar): siempre igual en todas.
    static func order(_ value: JSONValue) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value.anyValue], options: [.sortedKeys]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}
