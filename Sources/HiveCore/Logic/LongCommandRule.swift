import Foundation

/// Cuándo avisar que terminó algo largo en una sesión de Terminal que no estás mirando. Se le cuenta una vez
/// por segundo qué hay en primer plano.
public struct LongCommandRule {
    public struct Finished: Equatable, Sendable {
        /// La línea del comando (ver `CommandLabel`); nil si no se pudo leer.
        public let label: String?
        public let duration: TimeInterval
        public let ending: ProcessEnding
    }

    /// Lo que tarda menos no se avisa. Y si tocaste una tecla hace menos que esto, estabas ahí: saliste de
    /// vim, less o ssh, o lo cortaste con Ctrl+C.
    public static let threshold: TimeInterval = 10

    private struct Job {
        var command: ForegroundCommand
        let start: Date
        /// nil mientras no terminó.
        let ending: () -> ProcessEnding?
    }

    private struct Done {
        let command: ForegroundCommand
        let duration: TimeInterval
        /// nil si quedó suspendido (Ctrl+Z).
        let ending: ProcessEnding?

        var failed: Bool {
            switch ending {
            case .code(let code): code != 0
            case .signal: true
            case .unknown, nil: false
            }
        }
    }

    /// Desde que el shell dejó el prompt. `npm ci && npm run build` es un solo tramo con dos comandos.
    private var start: Date?
    private var current: Job?
    private var last: Done?
    private var longest: Done?
    /// Volvió al prompt. Recién a la segunda mirada se da por terminado: entre dos comandos de la misma
    /// línea también se pasa por ahí.
    private var end: Date?
    private var wasWatched = false

    public init() {}

    /// - Parameter watch: empieza a esperar el final de un comando y devuelve cómo preguntarlo.
    /// - Parameter isWatched: estás mirando esa terminal ahora mismo.
    /// - Returns: lo que hay que avisar, si hay algo.
    public mutating func observe(_ command: ForegroundCommand?, now: Date, isWatched: Bool, lastKey: Date,
                                 watch: (pid_t) -> () -> ProcessEnding?) -> Finished? {
        guard let command else {
            guard let start else { return nil }
            guard let end else {
                self.end = now
                wasWatched = isWatched
                finishCurrent(at: now)
                return nil
            }
            defer { self = LongCommandRule() }
            guard !wasWatched, !isWatched, end.timeIntervalSince(start) > Self.threshold,
                  end.timeIntervalSince(lastKey) > Self.threshold,
                  let last, last.ending != nil, let longest else { return nil }
            // De una línea con varios, el que la frenó; si salió bien, el más largo.
            let told = last.failed ? last : longest
            return told.ending.map { Finished(label: told.command.label, duration: end.timeIntervalSince(start), ending: $0) }
        }
        end = nil
        if start == nil { start = now }
        if current?.command.group == command.group {
            current?.command = command
        } else {
            finishCurrent(at: now)
            current = Job(command: command, start: now, ending: watch(command.group))
        }
        return nil
    }

    private mutating func finishCurrent(at now: Date) {
        guard let job = current else { return }
        current = nil
        // De varios unidos con «|» se sabe el código del primero, y el que vale es el del último.
        let ending = job.ending().map { job.command.isPipeline ? .unknown : $0 }
        let done = Done(command: job.command, duration: now.timeIntervalSince(job.start), ending: ending)
        last = done
        if longest.map({ done.duration > $0.duration }) ?? true { longest = done }
    }
}
