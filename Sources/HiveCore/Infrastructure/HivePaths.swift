import Foundation

/// Dónde guarda Hive sus datos. Es un valor (no un global) para que los tests usen una carpeta temporal.
public struct HivePaths: Sendable, Equatable {
    public let root: URL
    /// Donde el hook de permisos encuentra a la app (ver `PermissionDesk`). Aparte de `root` porque la dirección de
    /// un socket no puede pasar los 103 bytes, y las carpetas de los tests son largas.
    public var permissionsDir: URL

    public init(root: URL) {
        self.root = root
        permissionsDir = root.appendingPathComponent("permissions", isDirectory: true)
    }

    /// `HIVE_HOME` permite usar otra carpeta (útil para probar sin tocar tu estado real).
    public static func live(environment: [String: String] = ProcessInfo.processInfo.environment) -> HivePaths {
        if let home = environment["HIVE_HOME"], !home.isEmpty {
            return HivePaths(root: URL(fileURLWithPath: home, isDirectory: true))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return HivePaths(root: support.appendingPathComponent("Hive", isDirectory: true))
    }

    public var stateFile: URL { root.appendingPathComponent("state.json") }
    public var eventsDir: URL { root.appendingPathComponent("events", isDirectory: true) }
    public var binDir: URL { root.appendingPathComponent("bin", isDirectory: true) }
    public var eventBin: URL { binDir.appendingPathComponent("hive-event") }
    public var claudeSettings: URL { root.appendingPathComponent("claude-settings.json") }
    /// Los mismos ajustes más el statusLine de Hive, que guarda el uso de contexto y los límites de Claude.
    public var claudeSettingsWithUsage: URL { root.appendingPathComponent("claude-settings-usage.json") }
    /// Los dos anteriores para una segunda opinión, que no puede tocar archivos.
    public var claudeReadOnlySettings: URL { root.appendingPathComponent("claude-settings-read-only.json") }
    public var claudeReadOnlySettingsWithUsage: URL { root.appendingPathComponent("claude-settings-read-only-usage.json") }
    /// El hook que espera la respuesta a un permiso, y cualquiera de los ajustes de arriba con él.
    public var permissionBin: URL { binDir.appendingPathComponent("hive-permission") }
    public func answeringPermissions(_ settings: URL) -> URL {
        settings.deletingLastPathComponent().appendingPathComponent(settings.deletingPathExtension().lastPathComponent + "-permissions.json")
    }
    /// Lo último que Claude le pasó al statusLine de cada sesión (usage/<sesión>.json).
    public var usageDir: URL { root.appendingPathComponent("usage", isDirectory: true) }
    public var historyDir: URL { root.appendingPathComponent("history", isDirectory: true) }
    /// Lo de la cuenta en esta computadora: qué se subió y bajó, y los proyectos como se juntaron.
    public var syncDir: URL { root.appendingPathComponent("sync", isDirectory: true) }
    /// Copias del estado de antes de aplicar cambios de otra computadora (quedan las últimas 10).
    public var backupsDir: URL { root.appendingPathComponent("backups", isDirectory: true) }
    public var iconsDir: URL { root.appendingPathComponent("icons", isDirectory: true) }
    /// Las copias del guardián y por dónde se le habla (ver `GuardianHost`).
    public var nightFile: URL { root.appendingPathComponent("night.json") }
    public var racesFile: URL { root.appendingPathComponent("races.json") }
    public var guardianDir: URL { root.appendingPathComponent("guardian", isDirectory: true) }
    public var geminiDir: URL { root.appendingPathComponent("gemini", isDirectory: true) }
}

/// Compara rutas resolviendo `..`, barras finales y enlaces simbólicos (ej. /tmp → /private/tmp).
public func samePath(_ a: String, _ b: String) -> Bool {
    func normalize(_ p: String) -> String {
        URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path
    }
    return normalize(a) == normalize(b)
}
