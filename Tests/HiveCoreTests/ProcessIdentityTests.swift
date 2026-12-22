import Foundation
import Testing
@testable import HiveCore

@Suite("Reconocer un proceso antes de mandarle una señal")
struct ProcessIdentityTests {
    private func sleeper() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        return process
    }

    @Test("Le llega al mismo proceso; cuando terminó, ya no manda nada")
    func same() throws {
        let process = try sleeper()
        let identity = try #require(ProcessIdentity(pid: process.processIdentifier))
        #expect(identity.isRunning)
        #expect(identity == ProcessIdentity(pid: process.processIdentifier))
        #expect(identity.send(SIGTERM))
        process.waitUntilExit()
        #expect(process.terminationReason == .uncaughtSignal)
        #expect(!identity.isRunning && !identity.send(SIGTERM))
    }

    @Test("A otro que heredó el número no lo toca, ni solo ni con su grupo")
    func recycled() throws {
        let process = try sleeper()
        defer { process.terminate() }
        let now = try #require(ProcessIdentity(pid: process.processIdentifier))
        let old = ProcessIdentity(pid: now.pid, startedAt: now.startedAt - 1)
        #expect(!old.isRunning)
        #expect(!old.send(SIGKILL) && !old.send(SIGKILL, group: true))
        #expect(now.isRunning && process.isRunning)
    }

    @Test("Si no encabeza su grupo, la señal es solo para él: el grupo es de otro")
    func foreignGroup() throws {
        // `sh` sin control de trabajos: los dos `sleep` quedan en el grupo de `sh`.
        let shell = Process(), output = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "sleep 30 & echo $!; sleep 30 & echo $!; wait"]
        shell.standardOutput = output
        try shell.run()
        var text = ""
        while text.split(separator: "\n").count < 2 { text += String(decoding: output.fileHandleForReading.availableData, as: UTF8.self) }
        let pids = text.split(separator: "\n").compactMap { pid_t($0) }
        let first = try #require(ProcessIdentity(pid: pids[0])), second = try #require(ProcessIdentity(pid: pids[1]))
        #expect(first.send(SIGKILL, group: true))
        #expect(second.isRunning && shell.isRunning)
        second.send(SIGKILL)
        shell.waitUntilExit()
    }

    @Test("Sin proceso no hay identidad")
    func none() {
        #expect(ProcessIdentity(pid: 0) == nil && ProcessIdentity(pid: -1) == nil)
    }
}
