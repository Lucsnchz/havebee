import Darwin
import Foundation

/// Cómo terminó un proceso.
public enum ProcessEnding: Equatable, Sendable {
    case code(Int32)
    /// Lo cortó una señal.
    case signal(Int32)
    /// Terminó, pero macOS no dice cómo.
    case unknown
}

/// Espera el final de un proceso que no lanzamos nosotros (un comando que lanzó el shell) para saber su
/// código de salida. Hay que crearlo mientras corre; preguntar no espera.
public final class ProcessExitWatch {
    private let pid: pid_t
    private let queue: Int32
    /// Se consiguió que macOS avise.
    private let isWatching: Bool
    private var ending: ProcessEnding?

    public init(pid: pid_t) {
        self.pid = pid
        queue = kqueue()
        // De un proceso de otro usuario (`sudo`) se puede saber cuándo termina, pero no con qué código.
        isWatching = [UInt32(NOTE_EXIT) | UInt32(NOTE_EXITSTATUS), UInt32(NOTE_EXIT)].contains { [queue] flags in
            var event = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT), fflags: flags, data: 0, udata: nil)
            return kevent(queue, &event, 1, nil, 0, nil) == 0
        }
    }

    deinit { if queue >= 0 { close(queue) } }

    /// nil mientras sigue vivo.
    public func check() -> ProcessEnding? {
        if ending == nil { ending = isWatching ? pendingEvent() : (kill(pid, 0) != 0 && errno == ESRCH ? .unknown : nil) }
        return ending
    }

    private func pendingEvent() -> ProcessEnding? {
        var event = kevent()
        var now = timespec()
        guard kevent(queue, nil, 0, &event, 1, &now) == 1 else { return nil }
        guard event.fflags & UInt32(NOTE_EXITSTATUS) != 0 else { return .unknown }
        // Como en `wait`: abajo, la señal; después, el código.
        let status = Int32(truncatingIfNeeded: event.data)
        let signal = status & 0x7F
        return signal == 0 ? .code((status >> 8) & 0xFF) : .signal(signal)
    }
}
