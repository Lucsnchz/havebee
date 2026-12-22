import Foundation

/// Lo que se dicen Havebee y el guardián, el programa que es dueño de las terminales.
///
/// Cada terminal tiene su propia conexión. El guardián saluda con un `challenge`, quien se conecta lo devuelve en
/// `proof` junto con su pedido, el guardián contesta con `welcome` (y la terminal ya abierta, para escribirle directo) y
/// después manda lo que salió y lo que va saliendo.
/// Un guardián viejo atiende a una Havebee nueva: lo que se agregue tiene que ser opcional.
public enum GuardianMessage: UInt8, Sendable {
    // De Havebee (y `prologue`, de los dos).
    /// Lo que Havebee ya puso en la terminal, antes de lo que escriba el programa. Se manda antes del pedido, y vuelve
    /// solo al reconectarse. Del guardián: cómo estaba la terminal donde empieza lo que manda, si ya no tiene el principio.
    case prologue = 1
    case request = 2
    case resize = 3
    /// Lo que Havebee necesita saber de la sesión cuando vuelva.
    case note = 4
    case finish = 5
    /// Ya leí cómo terminó: no hace falta guardarla más.
    case forget = 6
    /// Los mismos bytes de `challenge`: el pedido es de quien está ahora del otro lado, y no de antes.
    case proof = 7

    // Del guardián.
    case welcome = 65
    case output = 66
    /// La salida que sigue es para este tamaño.
    case resized = 67
    /// Hasta acá, lo guardado; lo que sigue está pasando ahora.
    case live = 68
    case ended = 69
    /// Lo primero que manda: bytes al azar.
    case challenge = 70

    static let headerLength = 5
    /// Más grande que esto no es un mensaje: del otro lado hay otra cosa.
    static let longest = 64 << 20

    func framed(_ payload: some Collection<UInt8> = [UInt8]()) -> Data {
        var data = Data(capacity: Self.headerLength + payload.count)
        data.append(rawValue)
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: payload)
        return data
    }

    func framed(json payload: some Encodable) -> Data {
        // Son valores simples: no hay nada que pueda fallar.
        framed((try? JSONEncoder().encode(payload)) ?? Data())
    }
}

public struct GuardianRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        /// Abrir un programa en una terminal nueva.
        case start
        /// Volver a una que ya está abierta.
        case attach
        /// Qué terminales hay.
        case list
    }

    public struct Program: Codable, Equatable, Sendable {
        public var executable: String
        /// Sin el nombre del programa, que va primero solo.
        public var arguments: [String]
        /// `CLAVE=valor`.
        public var environment: [String]
        public var directory: String

        public init(executable: String, arguments: [String], environment: [String], directory: String) {
            self.executable = executable
            self.arguments = arguments
            self.environment = environment
            self.directory = directory
        }
    }

    public var action: Action
    public var id: UUID?
    public var program: Program?
    public var size: TerminalSize?
    public var note: Data?

    public init(_ action: Action, id: UUID? = nil, program: Program? = nil, size: TerminalSize? = nil, note: Data? = nil) {
        self.action = action
        self.id = id
        self.program = program
        self.size = size
        self.note = note
    }
}

/// Una terminal del guardián.
public struct GuardianSession: Codable, Equatable, Sendable {
    public var id: UUID
    public var pid: Int32
    public var directory: String
    public var note: Data?
    /// nil mientras corre.
    public var ending: GuardianEnding?
    /// Desde qué byte de todo lo que escribió se manda. Al volver, más que cero es que lo más viejo ya no está.
    public var start: Int?
    /// La cortaron y todavía se está cerrando. No se puede volver a ella, y conviene esperar antes de abrir otra vez lo mismo.
    public var isClosing: Bool?

    public init(id: UUID, pid: Int32, directory: String, note: Data? = nil, ending: GuardianEnding? = nil, start: Int? = nil,
                isClosing: Bool? = nil) {
        self.id = id
        self.pid = pid
        self.directory = directory
        self.note = note
        self.ending = ending
        self.start = start
        self.isClosing = isClosing
    }
}

/// Cómo terminó un programa: con un código, o sin ninguno si lo cortó una señal.
public struct GuardianEnding: Codable, Equatable, Sendable {
    public var code: Int32?

    public init(code: Int32?) { self.code = code }
}

public struct GuardianWelcome: Codable, Equatable, Sendable {
    /// La terminal pedida. Con `list`, nil.
    public var session: GuardianSession?
    public var sessions: [GuardianSession]?
    /// Por qué no se pudo, con el número de error de macOS.
    public var failure: Int32?

    public init(session: GuardianSession? = nil, sessions: [GuardianSession]? = nil, failure: Int32? = nil) {
        self.session = session
        self.sessions = sessions
        self.failure = failure
    }
}

/// Cómo cerrar un programa: con cuánto tiempo, y si se lo deja guardar antes.
public struct GuardianFinish: Codable, Equatable, Sendable {
    public var grace: TimeInterval
    /// Sin el SIGHUP del medio, que corta a un agente que todavía está guardando la conversación.
    public var letsItSave: Bool
    /// Nadie va a volver a buscarla: mientras termina de cerrarse figura así en la lista (`isClosing`), y después no está más.
    public var forgets: Bool?

    public init(grace: TimeInterval = 1, letsItSave: Bool = false, forgets: Bool = false) {
        self.grace = grace
        self.letsItSave = letsItSave
        self.forgets = forgets
    }
}

/// Junta los pedazos que llegan de un socket y saca los mensajes enteros.
struct GuardianInbox {
    struct Garbled: Error {}
    private var bytes: [UInt8] = []
    private var head = 0

    mutating func add(_ new: UnsafeRawBufferPointer) { bytes.append(contentsOf: new) }

    /// No llegó nada más que lo que ya se leyó.
    var isEmpty: Bool { head == bytes.count }

    /// El próximo mensaje, o nil si todavía no llegó entero. El tipo nil es de una versión más nueva: se saltea.
    mutating func next() throws -> (kind: GuardianMessage?, payload: ArraySlice<UInt8>)? {
        let available = bytes.count - head
        guard available >= GuardianMessage.headerLength else { return tidy() }
        let length = bytes[(head + 1)..<(head + 5)].reduce(0) { $0 << 8 | Int($1) }
        guard length <= GuardianMessage.longest else { throw Garbled() }
        guard available >= GuardianMessage.headerLength + length else { return tidy() }
        let first = head + GuardianMessage.headerLength
        let message = (GuardianMessage(rawValue: bytes[head]), bytes[first..<(first + length)])
        head = first + length
        return message
    }

    private mutating func tidy() -> (kind: GuardianMessage?, payload: ArraySlice<UInt8>)? {
        if head > 0 {
            bytes.removeFirst(head)
            head = 0
        }
        return nil
    }
}

extension GuardianMessage {
    static func decode<T: Decodable>(_ type: T.Type, from payload: some Collection<UInt8>) -> T? {
        try? JSONDecoder().decode(type, from: Data(payload))
    }
}
