import Foundation
@testable import HiveCore
@testable import HiveKit

/// Un guardián de verdad, adentro del test. Sigue aunque se cierre el store, como el otro sigue sin Havebee.
final class GuardianBench {
    let dir: URL
    let server: GuardianServer
    private let address: String

    init(_ change: (inout GuardianServer.Limits) -> Void = { _ in }) throws {
        // La dirección de un socket tiene que ser corta.
        var template = Array("/tmp/hive-k.XXXXXX".utf8CString)
        dir = URL(fileURLWithPath: String(cString: mkdtemp(&template)), isDirectory: true)
        address = dir.appendingPathComponent("g.sock").path
        var limits = GuardianServer.Limits()
        change(&limits)
        server = GuardianServer(listener: try GuardianSocket.listen(at: address), trust: GuardianTrust(requirement: nil), limits: limits) {}
        server.start()
    }

    deinit {
        let dir = dir, server = server
        server.finishAll(within: 0.1) {
            DispatchQueue.global().async {
                server.stop()
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    var access: GuardianAccess {
        let connect: @Sendable () throws -> Int32 = { [address] in try GuardianSocket.connect(to: address) }
        return GuardianAccess(trust: GuardianTrust(requirement: nil), connect: connect, running: { [connect] })
    }

    var sessions: [GuardianSession] { (try? GuardianConnection.sessions(of: access.connect, trust: access.trust)) ?? [] }
    var running: [GuardianSession] { sessions.filter { $0.ending == nil } }

    /// Un programa de mentira, en `sh`.
    func script(_ name: String, _ body: String) throws -> String {
        let file = dir.appendingPathComponent(name)
        try ("#!/bin/sh\n" + body).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }

    func touch(_ name: String) throws { try Data().write(to: dir.appendingPathComponent(name)) }
}

/// Lanza de verdad, con los agentes que diga el test.
final class ScriptedProcesses: ProcessStarting {
    var agents: [String: String] = [:]
    private(set) var launches = 0

    func resolve(_ binary: String, path: String) -> String? { agents[binary] }

    func start(_ terminal: HiveTerminalView, executable: String, args: [String], environment: [String], directory: String) {
        launches += 1
        terminal.startProcess(executable: executable, args: args, environment: environment, currentDirectory: directory)
    }
}
