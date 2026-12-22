import Foundation

/// Los guardianes de una carpeta, para el ícono de la barra de menú. Hay uno solo por carpeta.
public final class GuardianPlace: @unchecked Sendable {
    private let trust: GuardianTrust
    private let running: @Sendable () -> [@Sendable () throws -> Int32]
    // Se usa solo en `queue`.
    private let watch: GuardedWatch
    private let queue = DispatchQueue(label: "havebee.menu", qos: .utility)
    /// Mientras esté abierto, no se abre otro.
    private let lock: Int32

    /// nil si ya hay otro mirando.
    public convenience init?(directory: URL) { self.init(directory: directory, trust: .sameSigner()) }

    init?(directory: URL, trust: GuardianTrust) {
        lock = open(directory.appendingPathComponent(GuardianHost.menuLock).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return nil }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            close(lock)
            return nil
        }
        self.trust = trust
        running = { GuardianHost.running(in: directory) }
        watch = GuardedWatch(trust: trust, running: running, events: HivePaths(root: directory.deletingLastPathComponent()).eventsDir)
    }

    deinit { close(lock) }

    /// Si ya hay un ícono.
    static func isWatched(_ directory: URL) -> Bool {
        let lock = open(directory.appendingPathComponent(GuardianHost.menuLock).path, O_RDWR | O_CLOEXEC)
        guard lock >= 0 else { return false }
        defer { close(lock) }
        return flock(lock, LOCK_EX | LOCK_NB) != 0
    }

    /// nil si no se sabe (ver `GuardedWatch.works`).
    @MainActor
    public func read(_ done: @escaping @MainActor ([GuardedWork]?) -> Void) {
        queue.async { [self] in
            let works = watch.works()
            DispatchQueue.main.async { MainActor.assumeIsolated { done(works) } }
        }
    }

    /// Las cierra, dejando que los agentes guarden.
    @MainActor
    public func finish(_ works: [GuardedWork]) {
        for connect in running() {
            for session in (try? GuardianConnection.sessions(of: connect, trust: trust)) ?? [] {
                guard let work = works.first(where: { $0.id == session.id }) else { continue }
                GuardianConnection.discard(session.id, letsItSave: work.isAgent, trust: trust, connect: connect)
            }
        }
    }
}
