import Foundation

/// Cuándo avisar que terminó algo largo en una sesión de Terminal que no estás mirando. Se le cuenta una vez
/// por segundo qué hay en primer plano.
public struct LongCommandRule {
    public struct Finished: Equatable, Sendable {
        /// La línea del comando (ver `CommandLabel`); nil si no se pudo leer o si fueron muchos cortos.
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

    public init() {}

    /// - Parameter watch: empieza a esperar el final de un comando y devuelve cómo preguntarlo.
    /// - Parameter isWatched: estás mirando esa terminal ahora mismo.
    /// - Parameter lastInterrupt: la última vez que mandaste Ctrl+C, Ctrl+D o Ctrl+\.
    /// - Returns: lo que hay que avisar, si hay algo.
    public mutating func observe(_ command: ForegroundCommand?, now: Date, isWatched: Bool, lastKey: Date, lastInterrupt: Date,
                                 watch: (pid_t) -> () -> ProcessEnding?) -> Finished? {
        if let current, current.command.group != command?.group {
            finish(current, at: now, isWatched: isWatched, lastInterrupt: lastInterrupt)
        }
        guard let command else {
            guard let start else { return nil }
            guard let end else {
                self.end = now
                return nil
            }
            defer { self = LongCommandRule() }
            guard !isWatched, end.timeIntervalSince(start) > Self.threshold, end.timeIntervalSince(lastKey) > Self.threshold,
                  let last, let longest, let ending = last.ending else { return nil }
            // De una línea con varios, el que la frenó; si salió bien, el más largo.
            if last.failed { return Finished(label: last.command.label, duration: last.duration, ending: ending) }
            guard longest.duration > Self.threshold else {
                return Finished(label: nil, duration: end.timeIntervalSince(start), ending: ending)
            }
            return longest.ending.map { Finished(label: longest.command.label, duration: longest.duration, ending: $0) }
        }
        end = nil
        if start == nil { start = now }
        if current == nil {
            current = Job(command: command, start: now, ending: watch(command.group))
        } else {
            current?.command = command
        }
        return nil
    }

    private mutating func finish(_ job: Job, at now: Date, isWatched: Bool, lastInterrupt: Date) {
        current = nil
        // Lo viste terminar, o lo cortaste vos aunque haya tardado en cerrarse. Lo que siga en la terminal
        // se cuenta desde cero.
        guard !isWatched, lastInterrupt < job.start else {
            start = nil
            last = nil
            longest = nil
            return
        }
        var ending = job.ending()
        // El código de un programa que atendió un Ctrl+C.
        if ending == .code(130) { ending = .signal(SIGINT) }
        // De varios unidos con «|» se sabe el código del primero, y el que vale es el del último.
        if ending != nil, job.command.isPipeline { ending = .unknown }
        let done = Done(command: job.command, duration: now.timeIntervalSince(job.start), ending: ending)
        last = done
        if longest.map({ done.duration > $0.duration }) ?? true { longest = done }
    }
}
