import Foundation

/// Lo que esta computadora sabe de los proyectos y ajustes de la cuenta (`sync/projects.json`). No tiene nada
/// que no esté ya en el estado local o en la cuenta: si se pierde, se arma de nuevo bajando todo.
public struct ProjectSyncState: Codable, Equatable, Sendable {
    public var accountId: UUID
    /// El último reloj que dio esta computadora (para que nunca vuelva atrás, aunque cambie la hora).
    public var clockTime: Int64?
    public var clockCounter: UInt32?
    /// El documento de cada proyecto, como quedó después de juntar lo de acá con lo de la cuenta.
    public var documents: [String: SyncDocument] = [:]
    /// Las ramas, sesiones y comandos de cada proyecto que había acá la última vez: lo que falte en la
    /// próxima se quitó acá y se marca como borrado en todas.
    public var known: [String: Set<String>] = [:]
    /// Los proyectos que había acá la última vez: el que falte se quitó y se quita en todas.
    public var local: Set<String> = []
    /// «Ocultar en esta computadora».
    public var hidden: Set<String> = []
    /// Documentos por subir (cambiaron acá, o se juntaron con otro).
    public var pending: Set<String> = []
    /// La última copia del estado antes de aplicar cambios de otra computadora.
    public var lastBackup: Date?
    /// Los ajustes que viajan. Nil: todavía no se juntaron (la primera vez gana lo de la cuenta).
    public var settings: SyncDocument?
    public var settingsPending: Bool?
    /// Los ajustes que esta computadora ya sabe aplicar. Una versión anterior guarda en su documento los que no
    /// conoce sin usarlos: al actualizarla, los que falten acá se toman de ahí.
    public var settingsRead: Set<String>?
    /// Quién tiene cada sesión, como lo dijo la cuenta la última vez (`SessionLease`).
    public var leases: [String: SessionLease]?
    /// Cómo quedó la carpeta de cada sesión que se fue de acá: si vuelve y sigue igual, se reemplaza sin stash.
    public var sentTrees: [String: String]?
    /// Las sesiones que pediste acá («Seguir acá», «Seguir igual») y cuándo: solo esas se instalan cuando
    /// llegan. Una sesión que nadie pidió no se instala, aunque la cuenta diga que ahora es de acá.
    public var requested: [String: Date]?
    /// Las otras computadoras aprobadas que ya conocía esta: si aparece una nueva, se avisa. Nil: todavía no
    /// se miró (la primera vez no se avisa de las que ya estaban).
    public var knownComputers: Set<String>?
    /// El borrado de la cuenta del que ya se avisó (su fecha).
    public var deletionNotice: Date?
    /// Los paquetes que subió esta computadora: si nadie los instala, se borran a los 7 días.
    public var transfers: [String: Date]?
    /// Al salir de la cuenta se quitaron las sesiones de otras computadoras: al volver a entrar, los
    /// proyectos se vuelven a aplicar para que reaparezcan.
    public var reapply: Bool?
    /// Ya se tomó de los documentos el orden de las pestañas. Una versión anterior guarda ese campo sin usarlo
    /// (y no guarda esta marca): al actualizarla hay que leerlo antes de anotar lo de acá.
    public var tabsRead: Bool?

    public init(accountId: UUID) {
        self.accountId = accountId
    }

    public func clock(device: String) -> SyncClock {
        SyncClock(device: device, last: clockTime.map { ($0, clockCounter ?? 0) })
    }

    public mutating func remember(_ clock: SyncClock) {
        clockTime = clock.last?.time
        clockCounter = clock.last?.counter
    }

    /// El de esta cuenta, o uno vacío si no hay, no se puede leer o es de otra cuenta.
    public static func load(_ file: URL, accountId: UUID) -> ProjectSyncState {
        guard let state = load(file), state.accountId == accountId else { return ProjectSyncState(accountId: accountId) }
        return state
    }

    /// El que esté guardado, sea de la cuenta que sea.
    public static func load(_ file: URL) -> ProjectSyncState? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ProjectSyncState.self, from: $0) }
    }

    public func save(_ file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: file, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
