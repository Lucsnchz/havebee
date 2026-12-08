import Foundation
import HiveCore
import SystemConfiguration

/// Lo que «Seguir en otro dispositivo» necesita saber de esta Mac. En los tests, carpetas temporales.
public struct HandoffEnvironment: @unchecked Sendable {
    /// La carpeta de los paquetes: dentro de la que elegiste, o de iCloud Drive. Nil si no hay ninguna.
    public var root: () -> URL?
    /// La carpeta sincronizada que elegiste a mano (nil: iCloud Drive).
    public var customFolder: () -> URL?
    public var setCustomFolder: (URL?) -> Void
    public var machine: HandoffMachine
    /// Ya usaste la función en esta Mac: desde entonces se revisa sola si llegaron sesiones. Antes no,
    /// porque leer iCloud Drive la primera vez puede pedirte permiso.
    public var isEnabled: () -> Bool
    public var enable: () -> Void
    /// Se ofrece en los menús. En la app publicada queda escondida hasta probarla en dos Macs reales
    /// (spec tus-dispositivos.md, A4); para probarla: `defaults write com.lucianosanchez.hive handoffAvailable -bool true`.
    public var isAvailable: Bool

    public init(root: @escaping () -> URL?, customFolder: @escaping () -> URL? = { nil }, setCustomFolder: @escaping (URL?) -> Void = { _ in },
                machine: HandoffMachine, isEnabled: @escaping () -> Bool, enable: @escaping () -> Void, isAvailable: Bool = true) {
        self.root = root
        self.customFolder = customFolder
        self.setCustomFolder = setCustomFolder
        self.machine = machine
        self.isEnabled = isEnabled
        self.enable = enable
        self.isAvailable = isAvailable
    }

    /// Sin carpeta: la función avisa que falta iCloud Drive.
    public static let disabled = HandoffEnvironment(root: { nil }, machine: HandoffMachine(id: UUID(), name: "Mac", home: NSHomeDirectory()),
                                                    isEnabled: { false }, enable: {})

    static let folderKey = "handoffFolder"
    static let machineKey = "handoffMachineId"
    static let enabledKey = "handoffEnabled"
    static let availableKey = "handoffAvailable"

    public static func live(home: URL, defaults: UserDefaults = .standard) -> HandoffEnvironment {
        let id = defaults.string(forKey: machineKey).flatMap(UUID.init(uuidString:)) ?? {
            let new = UUID()
            defaults.set(new.uuidString, forKey: machineKey)
            return new
        }()
        let name = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? Host.current().localizedName ?? "Mac"
        let custom = { defaults.string(forKey: folderKey).map { URL(fileURLWithPath: $0, isDirectory: true) } }
        return HandoffEnvironment(
            root: { (custom() ?? Handoff.iCloudDrive(home: home)).map(Handoff.packagesFolder(in:)) },
            customFolder: custom,
            setCustomFolder: { defaults.set($0?.path, forKey: folderKey) },
            machine: HandoffMachine(id: id, name: name, home: home.path),
            isEnabled: { defaults.bool(forKey: enabledKey) },
            enable: { defaults.set(true, forKey: enabledKey) },
            isAvailable: defaults.bool(forKey: availableKey))
    }
}
