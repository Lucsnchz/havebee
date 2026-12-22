import Foundation

/// Lo que corre en primer plano en una terminal, fuera del propio shell.
public struct ForegroundCommand: Equatable, Sendable {
    /// Su grupo de procesos: el shell le da uno a cada comando.
    public let group: pid_t
    /// La línea para mostrar (ver `CommandLabel`); nil si no se pudo leer.
    public let label: String?
    /// Son varios unidos con «|».
    public let isPipeline: Bool

    public init(group: pid_t, label: String?, isPipeline: Bool = false) {
        self.group = group
        self.label = label
        self.isPipeline = isPipeline
    }

    /// Con lo que ya se sabía del mismo comando. Los de un «|» van terminando de a uno: que quede uno solo no
    /// lo hace un comando suelto, y la línea que se leyó mientras vivía sigue valiendo.
    public func updating(_ earlier: ForegroundCommand?) -> ForegroundCommand {
        guard let earlier, earlier.group == group else { return self }
        return ForegroundCommand(group: group, label: label ?? earlier.label, isPipeline: isPipeline || earlier.isPipeline)
    }
}
