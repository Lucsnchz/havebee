import Foundation
import Testing
@testable import HiveCore

@Suite("Avisar que terminó algo largo en una Terminal")
struct LongCommandRuleTests {
    /// Una terminal mirada una vez por segundo.
    private final class Bench {
        var rule = LongCommandRule()
        var second = 0.0
        var isWatched = false
        var lastKey = -1_000.0
        var lastInterrupt = -1_000.0
        /// Cómo terminó cada grupo; los que no están siguen vivos.
        var endings: [pid_t: ProcessEnding] = [:]
        private(set) var told: [LongCommandRule.Finished] = []

        func look(_ command: ForegroundCommand?, seconds: Int = 1) {
            for _ in 0..<seconds {
                second += 1
                let finished = rule.observe(command, now: Date(timeIntervalSince1970: second), isWatched: isWatched,
                                            lastKey: Date(timeIntervalSince1970: lastKey),
                                            lastInterrupt: Date(timeIntervalSince1970: lastInterrupt),
                                            watch: { [self] group in { self.endings[group] } })
                if let finished { told.append(finished) }
            }
        }

        /// Corre `seconds` segundos, termina y el shell vuelve al prompt.
        func run(_ label: String?, group: pid_t = 1, seconds: Int, ending: ProcessEnding?, isPipeline: Bool = false) {
            look(ForegroundCommand(group: group, label: label, isPipeline: isPipeline), seconds: seconds)
            endings[group] = ending
        }

        func prompt() { look(nil, seconds: 3) }

        /// Ctrl+C, Ctrl+D o Ctrl+\.
        func interrupt() {
            lastKey = second
            lastInterrupt = second
        }
    }

    @Test("Más de 10 segundos: dice qué terminó, cuánto tardó y cómo, una sola vez")
    func finished() {
        let bench = Bench()
        bench.prompt()
        bench.run("npm run build", seconds: 134, ending: .code(0))
        bench.prompt()
        bench.prompt()
        #expect(bench.told == [.init(label: "npm run build", duration: 134, ending: .code(0))])
        bench.run("ls", group: 2, seconds: 10, ending: .code(0))
        bench.prompt()
        #expect(bench.told.count == 1, "10 segundos justos no alcanzan")
        bench.run("npm test", group: 3, seconds: 11, ending: .code(1))
        bench.prompt()
        #expect(bench.told.last == .init(label: "npm test", duration: 11, ending: .code(1)))
    }

    @Test("No, si la estabas mirando al terminar o si tocaste una tecla recién")
    func youWereThere() {
        let watched = Bench()
        watched.run("npm run build", seconds: 60, ending: .code(0))
        watched.isWatched = true
        watched.look(nil)
        // Te fuiste justo después: igual la viste terminar.
        watched.isWatched = false
        watched.prompt()
        #expect(watched.told.isEmpty)
        // La mirabas mientras corría, pero no cuando terminó.
        watched.isWatched = true
        watched.run("npm run build", group: 2, seconds: 30, ending: .code(0))
        watched.isWatched = false
        watched.prompt()
        #expect(watched.told.count == 1)

        // vim, less, ssh: los cerraste vos, y a veces tardan un poco en irse.
        let interactive = Bench()
        interactive.look(ForegroundCommand(group: 1, label: "vim nota.txt"), seconds: 600)
        interactive.lastKey = interactive.second
        interactive.look(ForegroundCommand(group: 1, label: "vim nota.txt"), seconds: 4)
        interactive.endings[1] = .code(0)
        interactive.prompt()
        #expect(interactive.told.isEmpty)
    }

    @Test("Una línea con varios comandos avisa una vez, al final: el que falló o el más largo")
    func chain() {
        let good = Bench()
        good.run("npm ci", group: 1, seconds: 8, ending: .code(0))
        good.look(nil)
        good.run("npm run build", group: 2, seconds: 30, ending: .code(0))
        good.run("npm run lint", group: 3, seconds: 2, ending: .code(0))
        good.prompt()
        // El tiempo es el suyo, no el de toda la línea.
        #expect(good.told == [.init(label: "npm run build", duration: 30, ending: .code(0))])

        let bad = Bench()
        bad.run("npm run build", group: 1, seconds: 30, ending: .code(0))
        bad.run("npm test", group: 2, seconds: 3, ending: .code(2))
        bad.prompt()
        #expect(bad.told == [.init(label: "npm test", duration: 3, ending: .code(2))])

        // Muchos cortos (un `for`): ninguno tardó eso, así que no se nombra a uno.
        let loop = Bench()
        for group in 1...20 { loop.run("php artisan importar", group: pid_t(group), seconds: 2, ending: .code(0)) }
        loop.prompt()
        #expect(loop.told == [.init(label: nil, duration: 40, ending: .code(0))])
    }

    @Test("El que viste terminar no cuenta para el que lanzaste enseguida")
    func watchedFirst() {
        let bench = Bench()
        bench.isWatched = true
        bench.run("npm run build", group: 1, seconds: 300, ending: .code(0))
        bench.look(nil)
        bench.look(ForegroundCommand(group: 2, label: "npm test"))
        bench.isWatched = false
        bench.run("npm test", group: 2, seconds: 15, ending: .code(0))
        bench.prompt()
        #expect(bench.told == [.init(label: "npm test", duration: 16, ending: .code(0))])

        // Ni siquiera si falló: también lo viste. Y lo que quedó es corto.
        let failed = Bench()
        failed.isWatched = true
        failed.run("npm run build", group: 1, seconds: 300, ending: .code(1))
        failed.look(nil)
        failed.isWatched = false
        failed.run("ls", group: 2, seconds: 5, ending: .code(0))
        failed.prompt()
        #expect(failed.told.isEmpty)
    }

    @Test("Lo que cortaste vos no avisa, tarde lo que tarde en cerrarse")
    func interrupted() {
        let docker = Bench()
        docker.look(ForegroundCommand(group: 1, label: "docker compose up"), seconds: 200)
        docker.interrupt()
        docker.run("docker compose up", group: 1, seconds: 90, ending: .code(130))
        docker.prompt()
        #expect(docker.told.isEmpty)

        // El que sigue en la misma línea no lo cortaste.
        docker.look(ForegroundCommand(group: 2, label: "npm run dev"), seconds: 60)
        docker.interrupt()
        docker.run("npm run dev", group: 2, seconds: 2, ending: .signal(2))
        docker.run("npm run build", group: 3, seconds: 30, ending: .code(0))
        docker.prompt()
        #expect(docker.told == [.init(label: "npm run build", duration: 30, ending: .code(0))])

        // Lo frenaron desde otro lado: con 130 se cortó, no falló.
        docker.run("npm run dev", group: 4, seconds: 30, ending: .code(130))
        docker.prompt()
        #expect(docker.told.last == .init(label: "npm run dev", duration: 30, ending: .signal(2)))
    }

    @Test("Suspendido con Ctrl+Z no terminó; con «|», no se sabe cómo")
    func unknown() {
        let suspended = Bench()
        suspended.run("npm run dev", seconds: 60, ending: nil)
        suspended.prompt()
        #expect(suspended.told.isEmpty)

        let pipeline = Bench()
        pipeline.run("php artisan test", seconds: 60, ending: .code(1), isPipeline: true)
        pipeline.prompt()
        #expect(pipeline.told == [.init(label: "php artisan test", duration: 60, ending: .unknown)])
    }

    @Test("Lo que se sabía de un «|» no se pierde cuando van terminando")
    func updating() {
        let whole = ForegroundCommand(group: 7, label: "cat registro", isPipeline: true)
        #expect(ForegroundCommand(group: 7, label: nil).updating(whole) == whole)
        #expect(ForegroundCommand(group: 8, label: nil).updating(whole) == ForegroundCommand(group: 8, label: nil))
    }
}

@Suite("Cómo terminó un proceso ajeno")
struct ProcessExitWatchTests {
    /// Un `sh` que lanza el comando, como el shell de una terminal: el comando no es hijo nuestro.
    private func ending(of command: String) async throws -> ProcessEnding? {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "/bin/sh -c '\(command)' & echo $!; wait"]
        let output = Pipe()
        shell.standardOutput = output
        try shell.run()
        // Sin `waitUntilExit`: después de un await puede seguir en otro hilo y ahí a veces no vuelve nunca.
        defer { if shell.isRunning { shell.terminate() } }
        let pid = try #require(pid_t(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        let watch = ProcessExitWatch(pid: pid)
        #expect(watch.check() == nil, "todavía corre")
        for _ in 0..<400 {
            if let ending = watch.check() {
                #expect(watch.check() == ending, "se puede volver a preguntar")
                return ending
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    @Test("El código de salida, o la señal que lo cortó")
    func endings() async throws {
        #expect(try await ending(of: "sleep 0.6; exit 0") == .code(0))
        #expect(try await ending(of: "sleep 0.6; exit 7") == .code(7))
        #expect(try await ending(of: "sleep 0.6; kill -9 $$") == .signal(9))
    }

    @Test("Uno que ya no está terminó, pero no se sabe cómo; uno de otro usuario sigue vivo")
    func others() throws {
        let gone = Process()
        gone.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try gone.run()
        gone.waitUntilExit()
        #expect(ProcessExitWatch(pid: gone.processIdentifier).check() == .unknown)
        #expect(ProcessExitWatch(pid: 1).check() == nil)
    }
}
