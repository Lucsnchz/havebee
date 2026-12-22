import Foundation

/// Lo que corre en primer plano en una terminal, fuera del propio shell.
public struct ForegroundCommand: Equatable, Sendable {
    /// Su grupo de procesos: el shell le da uno a cada comando.
    public let group: pid_t
    /// La línea para mostrar (ver `CommandLabel`); nil si no se pudo leer.
    public let label: String?

    public init(group: pid_t, label: String?) {
        self.group = group
        self.label = label
    }
}
