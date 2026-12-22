import Foundation

/// Un proceso, reconocido también por cuándo arrancó: macOS vuelve a usar los números, y una señal que
/// se manda un rato después no le puede llegar a otro que heredó el mismo.
public struct ProcessIdentity: Equatable, Sendable {
    public let pid: pid_t
    /// Microsegundos desde 1970.
    let startedAt: UInt64

    init(pid: pid_t, startedAt: UInt64) {
        self.pid = pid
        self.startedAt = startedAt
    }

    /// nil si no hay un proceso con ese número.
    public init?(pid: pid_t) {
        guard let startedAt = Self.startTime(of: pid) else { return nil }
        self.init(pid: pid, startedAt: startedAt)
    }

    public var isRunning: Bool { Self.startTime(of: pid) == startedAt }

    /// Manda la señal solo si sigue siendo el mismo proceso. `group`: también a los que lanzó y siguen en
    /// su grupo, si es el que lo encabeza (el de otro no se toca).
    @discardableResult
    public func send(_ signal: Int32, group: Bool = false) -> Bool {
        guard isRunning else { return false }
        return kill(group && getpgid(pid) == pid ? -pid : pid, signal) == 0
    }

    private static func startTime(of pid: pid_t) -> UInt64? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }
}
