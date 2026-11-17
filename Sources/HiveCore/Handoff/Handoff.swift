import Foundation

/// «Seguir en otro dispositivo»: las sesiones viajan en un paquete por una carpeta que sincronizan tus dos
/// Macs (iCloud Drive). Cada paquete es una carpeta con un `manifest.json` y lo que hace falta para
/// retomar cada sesión allá: su conversación, su historial y el código que no está en ningún remoto.
public enum Handoff {
    /// Sube si el paquete cambia de una forma que una versión anterior no sabría leer.
    public static let format = 1
    public static let manifestName = "manifest.json"

    /// iCloud Drive, si está activado en esta Mac.
    public static func iCloudDrive(home: URL) -> URL? {
        let drive = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        return FileManager.default.fileExists(atPath: drive.path) ? drive : nil
    }

    /// Donde van los paquetes dentro de una carpeta sincronizada (en Finder: iCloud Drive › Havebee › Sesiones en camino).
    public static func packagesFolder(in synced: URL) -> URL {
        synced.appendingPathComponent("Havebee", isDirectory: true).appendingPathComponent("Sesiones en camino", isDirectory: true)
    }

    /// Los paquetes que hay en la carpeta, del más nuevo al más viejo. Leer un manifiesto que iCloud
    /// todavía no bajó lo baja: llamarla fuera del hilo principal.
    public static func packages(in root: URL) -> [HandoffPackage] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return [] }
        var found: [HandoffPackage] = []
        for name in names where !name.hasPrefix(".") {
            let url = root.appendingPathComponent(name, isDirectory: true)
            guard let data = try? Data(contentsOf: url.appendingPathComponent(manifestName)),
                  let manifest = try? decoder.decode(HandoffManifest.self, from: data) else { continue }
            found.append(HandoffPackage(url: url, manifest: manifest))
        }
        return found.sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    /// Saca sesiones de un paquete (las que ya se trajeron, o las que retomaste en la Mac de origen). Si
    /// no queda ninguna, borra el paquete.
    public static func remove(sessions: Set<UUID>, from package: HandoffPackage) throws {
        guard !sessions.isEmpty else { return }
        let fm = FileManager.default
        var manifest = package.manifest
        manifest.items.removeAll { sessions.contains($0.id) }
        guard !manifest.items.isEmpty else {
            try fm.removeItem(at: package.url)
            return
        }
        try encoder.encode(manifest).write(to: package.url.appendingPathComponent(manifestName), options: .atomic)
        for id in sessions { try? fm.removeItem(at: package.url.appendingPathComponent(id.uuidString, isDirectory: true)) }
    }

    /// La carpeta donde Claude guarda las conversaciones de un directorio: cada carácter que no es una
    /// letra o un número de ASCII pasa a ser un guion ("/Users/vos/Herd/tienda" → "-Users-vos-Herd-tienda").
    public static func claudeProjectFolder(_ directory: String) -> String {
        String(String.UnicodeScalarView(directory.utf16.map { unit -> Unicode.Scalar in
            if let scalar = Unicode.Scalar(unit), scalar.isASCII,
               CharacterSet.alphanumerics.contains(scalar) { return scalar }
            return "-"
        }))
    }

    /// Grok agrupa sus sesiones por directorio en carpetas con la ruta codificada ("%2FUsers%2Fvos…").
    /// Si la carpeta de origen se armó así, la de esta Mac se arma igual con la ruta nueva.
    public static func grokFolder(_ folder: String, from source: String, to target: String) -> String {
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encodings: [(String) -> String?] = [
            { $0.addingPercentEncoding(withAllowedCharacters: unreserved) },
            { $0.replacingOccurrences(of: "/", with: "%2F") },
        ]
        for encode in encodings where encode(source) == folder {
            if let encoded = encode(target) { return encoded }
        }
        return folder
    }

    /// El remoto sin protocolo, usuario ni `.git`, para comparar el mismo repo en dos Macs
    /// ("git@gitlab.com:vos/tienda.git" y "https://gitlab.com/vos/tienda" son el mismo).
    public static func normalizedRemote(_ url: String) -> String {
        var text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        if let at = text.firstIndex(of: "@"), !text[..<at].contains("/") { text = String(text[text.index(after: at)...]) }
        // Sintaxis scp de ssh (host:ruta): el primer ":" separa el host, salvo que sea un puerto.
        if let colon = text.firstIndex(of: ":"), !text[..<colon].contains("/") {
            let rest = text[text.index(after: colon)...]
            let port = rest.prefix { $0.isNumber }
            text = port.isEmpty || !rest.dropFirst(port.count).hasPrefix("/")
                ? String(text[..<colon]) + "/" + rest
                : String(text[..<colon]) + String(rest.dropFirst(port.count))
        }
        while text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix(".git") { text.removeLast(4) }
        guard let slash = text.firstIndex(of: "/") else { return text.lowercased() }
        return text[..<slash].lowercased() + text[slash...]
    }

    /// La ruta de esta Mac que corresponde a una de la otra: lo que estaba dentro de su carpeta
    /// personal va dentro de la tuya ("/Users/oficina/Herd/x" → "/Users/casa/Herd/x").
    public static func mapPath(_ path: String, fromHome source: String, toHome target: String) -> String {
        let home = source.hasSuffix("/") ? String(source.dropLast()) : source
        guard !home.isEmpty else { return path }
        if path == home { return target }
        guard path.hasPrefix(home + "/") else { return path }
        return (target as NSString).appendingPathComponent(String(path.dropFirst(home.count + 1)))
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// Esta Mac, para saber de dónde viene un paquete (y no ofrecerte los que mandaste vos).
public struct HandoffMachine: Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// Tu carpeta personal en esa Mac: ubica los proyectos si en la otra tu usuario se llama distinto.
    public var home: String

    public init(id: UUID, name: String, home: String) {
        self.id = id
        self.name = name
        self.home = home
    }
}

public struct HandoffManifest: Codable, Sendable, Identifiable, Equatable {
    public var format: Int
    public var id: UUID
    public var createdAt: Date
    public var machine: HandoffMachine
    public var items: [HandoffItem]

    public init(format: Int = Handoff.format, id: UUID, createdAt: Date, machine: HandoffMachine, items: [HandoffItem]) {
        self.format = format
        self.id = id
        self.createdAt = createdAt
        self.machine = machine
        self.items = items
    }
}

/// Un paquete en la carpeta sincronizada.
public struct HandoffPackage: Sendable, Identifiable, Equatable {
    public var url: URL
    public var manifest: HandoffManifest
    public var id: UUID { manifest.id }

    public init(url: URL, manifest: HandoffManifest) {
        self.url = url
        self.manifest = manifest
    }

    /// Lo que todavía no terminó de llegar (iCloud muestra el archivo antes de bajarlo entero).
    /// Vacío: el paquete está completo. Pide a iCloud que baje lo que falta.
    public func missingFiles() -> [String] {
        var missing: [String] = []
        for item in manifest.items {
            var expected = item.files.map { ($0.stored, $0.size) }
            if let bundle = item.code?.bundle { expected.append((bundle, item.code?.bundleSize ?? -1)) }
            for (stored, size) in expected {
                let file = url.appendingPathComponent(item.session.id.uuidString).appendingPathComponent(stored)
                let values = try? file.resourceValues(forKeys: [.fileSizeKey, .ubiquitousItemDownloadingStatusKey])
                let downloaded = values?.ubiquitousItemDownloadingStatus.map { $0 == .current } ?? true
                if !downloaded || values?.fileSize.map(Int64.init) != size {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: file)
                    missing.append(stored)
                }
            }
        }
        return missing
    }

    /// Si iCloud ya subió todo el paquete (fuera de iCloud, siempre). Devuelve lo subido y el total, en bytes.
    public func uploadProgress() -> (uploaded: Int64, total: Int64) {
        var uploaded: Int64 = 0
        var total: Int64 = 0
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .ubiquitousItemIsUploadedKey]) else {
            return (0, 0)
        }
        for case let file as URL in walker {
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .ubiquitousItemIsUploadedKey]),
                  values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            total += size
            if values.ubiquitousItemIsUploaded ?? true { uploaded += size }
        }
        return (uploaded, total)
    }
}

/// Una sesión dentro del paquete, con su proyecto y su rama tal como estaban en el otro dispositivo.
public struct HandoffItem: Codable, Sendable, Identifiable, Equatable {
    public var project: HandoffProject
    public var branch: HandoffBranch
    public var session: Session
    /// La carpeta donde trabajaba la sesión en el otro dispositivo.
    public var directory: String
    /// Nil en «Terminales» o si el repo todavía no tenía commits.
    public var code: HandoffCode?
    public var files: [HandoffFile]

    public var id: UUID { session.id }

    public init(project: HandoffProject, branch: HandoffBranch, session: Session, directory: String,
                code: HandoffCode?, files: [HandoffFile]) {
        self.project = project
        self.branch = branch
        self.session = session
        self.directory = directory
        self.code = code
        self.files = files
    }

    /// Viaja la conversación del agente (no solo el historial de Havebee).
    public var carriesConversation: Bool { files.contains { $0.place != .history } }
}

public struct HandoffProject: Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var path: String
    /// URLs de los remotos, primero `origin`.
    public var remotes: [String]
    public var isScratch: Bool
    public var color: TintColor?
    /// Sin las imágenes elegidas a mano: su archivo no está en el otro dispositivo.
    public var icon: ProjectIcon?
    public var commands: [ProjectCommand]

    public init(id: UUID, name: String, path: String, remotes: [String], isScratch: Bool, color: TintColor?,
                icon: ProjectIcon?, commands: [ProjectCommand]) {
        self.id = id
        self.name = name
        self.path = path
        self.remotes = remotes
        self.isScratch = isScratch
        self.color = color
        self.icon = icon
        self.commands = commands
    }
}

public struct HandoffBranch: Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var mode: BranchMode
    public var worktreePath: String?
    public var color: TintColor?

    public init(id: UUID, name: String, mode: BranchMode, worktreePath: String?, color: TintColor?) {
        self.id = id
        self.name = name
        self.mode = mode
        self.worktreePath = worktreePath
        self.color = color
    }
}

/// El código de la carpeta de la sesión: dónde estaba y lo que no se puede bajar de un remoto.
public struct HandoffCode: Codable, Sendable, Equatable {
    /// La rama de git de la carpeta (nil con HEAD desacoplado).
    public var branch: String?
    public var head: String
    /// Commit hijo de `head` con los cambios sin commitear, archivos nuevos incluidos (no los ignorados).
    public var snapshot: String?
    /// Cómo estaba la carpeta (el árbol de git con los cambios): al volver, si sigue igual, lo que
    /// quedó acá se puede reemplazar sin guardarlo aparte.
    public var tree: String
    /// La rama remota que seguía ("origin/checkout").
    public var upstream: String?
    /// Archivo del paquete con los commits que no estaban en ningún remoto, y el de los cambios.
    public var bundle: String?
    public var bundleSize: Int64?
    public var changedFiles: Int
    public var unpushedCommits: Int

    public init(branch: String?, head: String, snapshot: String?, tree: String, upstream: String?, bundle: String?,
                bundleSize: Int64?, changedFiles: Int, unpushedCommits: Int) {
        self.branch = branch
        self.head = head
        self.snapshot = snapshot
        self.tree = tree
        self.upstream = upstream
        self.bundle = bundle
        self.bundleSize = bundleSize
        self.changedFiles = changedFiles
        self.unpushedCommits = unpushedCommits
    }
}

/// Un archivo de la conversación o del historial, comprimido dentro del paquete.
public struct HandoffFile: Codable, Sendable, Hashable {
    public enum Place: String, Codable, Sendable {
        /// Dentro de la carpeta de Claude para el directorio de la sesión (projects/<carpeta>/).
        case claude
        /// Dentro de ~/.codex.
        case codex
        /// Dentro de ~/.grok.
        case grok
        /// Dentro del historial de Havebee.
        case history
    }

    public var place: Place
    /// Dónde va, relativo a `place`.
    public var path: String
    /// Dónde está dentro de la carpeta de la sesión en el paquete.
    public var stored: String
    /// Tamaño de lo guardado (comprimido): así se sabe si iCloud ya lo bajó entero.
    public var size: Int64

    public init(place: Place, path: String, stored: String, size: Int64) {
        self.place = place
        self.path = path
        self.stored = stored
        self.size = size
    }
}

/// Lo que no salió, para mostrarlo.
public struct HandoffFailure: Sendable, Equatable, Identifiable {
    public var sessionId: UUID
    public var name: String
    public var message: String
    public var id: UUID { sessionId }

    public init(sessionId: UUID, name: String, message: String) {
        self.sessionId = sessionId
        self.name = name
        self.message = message
    }
}

public struct HandoffError: Error, LocalizedError, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
