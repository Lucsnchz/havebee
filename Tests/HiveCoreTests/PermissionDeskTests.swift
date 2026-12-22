import Darwin
import Foundation
import Testing
@testable import HiveCore

/// La app y el hook de verdad, con lo que le mandaría Claude. Nada corre un agente.
@Suite("Permisos: el hook que espera la respuesta", .serialized)
struct PermissionDeskTests {
    /// Los scripts instalados y una carpeta corta para el socket.
    final class Bench: @unchecked Sendable {
        let dir = TempDir()
        var paths: HivePaths
        let desk: PermissionDesk
        let session = UUID(), launch = UUID()
        private let lock = NSCondition()
        private var events: [PermissionDesk.Event] = []

        init() throws {
            paths = HivePaths(root: dir.url.appendingPathComponent("Application Support/Hive"))
            paths.permissionsDir = TestTemp.root.appendingPathComponent("p" + UUID().uuidString.prefix(8))
            try EventBridge.install(paths: paths)
            desk = PermissionDesk(folder: paths.permissionsDir)
        }

        func start() throws { try desk.start { [weak self] in self?.record($0) } }

        private func record(_ event: PermissionDesk.Event) {
            lock.withLock { events.append(event); lock.broadcast() }
        }

        /// Espera al próximo evento.
        func next(timeout: TimeInterval = 10) -> PermissionDesk.Event? {
            lock.withLock {
                let deadline = Date().addingTimeInterval(timeout)
                while events.isEmpty { if !lock.wait(until: deadline) { return nil } }
                return events.removeFirst()
            }
        }

        func ask() throws -> PermissionAsk {
            guard case .asked(let ask) = next() else { throw CocoaError(.featureUnsupported) }
            return ask
        }

        /// Corre el hook como Claude: con `sh -c`, el pedido por la entrada y el comando de los ajustes.
        func hook(_ payload: String = PermissionDeskTests.payload, environment: [String: String] = [:]) -> Hook {
            let input = dir.write("pedido-\(UUID().uuidString).json", payload)
            let settings = JSONValue.parse((try? Data(contentsOf: paths.answeringPermissions(paths.claudeSettings))) ?? Data())
            let command = settings?["hooks"]?["PermissionRequest"]?.array?.last?["hooks"]?.array?.first?["command"]?.string ?? "exit 9"
            let env = ["HIVE_PERMISSION_BIN": paths.permissionBin.path, "HIVE_PERMISSION_DIR": paths.permissionsDir.path,
                       "HIVE_SESSION_ID": session.uuidString, "HIVE_LAUNCH_ID": launch.uuidString].merging(environment) { $1 }
            return Hook("\(command) < \(shellQuote(input.path))", environment: env)
        }
    }

    struct Ending {
        let result: CommandResult?
        let seconds: TimeInterval
        /// Terminó sin decir nada y sin esperar a nadie.
        var isPromptSilence: Bool { result == CommandResult(status: 0) && seconds < 2 }
    }

    /// Una corrida del hook en otro hilo.
    final class Hook: @unchecked Sendable {
        private let done = DispatchSemaphore(value: 0)
        private var result: CommandResult?
        private var seconds: TimeInterval = 0

        init(_ command: String, environment: [String: String]) {
            Thread.detachNewThread { [self] in
                let start = ContinuousClock.now
                result = ProcessCommandRunner().run("/bin/sh", ["-c", command], cwd: nil, environment: environment, timeout: 30)
                seconds = TimeInterval((ContinuousClock.now - start).components.seconds)
                done.signal()
            }
        }

        /// Lo que contestó, y cuántos segundos enteros tardó.
        func finish() -> Ending {
            _ = done.wait(timeout: .now() + 40)
            return Ending(result: result, seconds: seconds)
        }
    }

    static let payload = #"{"session_id":"c-1","cwd":"/code/app","permission_mode":"default","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"echo 'ñandú'\nrm -rf storage","description":"Borra"},"permission_suggestions":[{"type":"addRules","behavior":"allow"}]}"#

    func decision(_ result: CommandResult?) -> JSONValue? {
        result.flatMap { JSONValue.parse($0.stdout) }?["hookSpecificOutput"]
    }

    @Test("El motivo del rechazo llega entero aunque traiga apóstrofos o comillas, como en inglés")
    func quotedReason() throws {
        let reason = #"Don't look for "another" way: $HOME `date` \ ñ"#
        let shell = Process(), output = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-f", "-c", "decision=\(PermissionBridge.denied(reason))\nprint -r -- \"$decision\""]
        shell.standardOutput = output
        try shell.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        shell.waitUntilExit()
        #expect(JSONValue.parse(text) == ["behavior": "deny", "message": .string(reason)])
    }

    @Test("«Permitir una vez» llega a Claude como un permiso solo para ese pedido", arguments: [true, false])
    func answers(allow: Bool) throws {
        let bench = try Bench()
        try bench.start()
        let hook = bench.hook()
        let ask = try bench.ask()
        #expect(ask.sessionId == bench.session && ask.launchId == bench.launch)
        #expect(ask.payload["tool_input"]?["command"]?.string == "echo 'ñandú'\nrm -rf storage")
        bench.desk.hold(ask.id)
        bench.desk.answer(ask.id, allow: allow)
        #expect(bench.next() == .ended(ask.id, delivered: true))
        let result = try #require(hook.finish().result)
        #expect(result.ok && result.stderr.isEmpty)
        let output = try #require(decision(result))
        #expect(output["hookEventName"] == "PermissionRequest")
        // Nunca reglas nuevas («permitir siempre») ni otra entrada que la que se mostró.
        let expected: JSONValue = allow ? ["behavior": "allow"] : ["behavior": "deny", "message": .string(PermissionBridge.denial)]
        #expect(output["decision"] == expected)
    }

    @Test("Sin la app, con la app que no contesta o si suelta el pedido, el hook termina enseguida sin decir nada")
    func silence() throws {
        let bench = try Bench()
        // Cerrada: no hay nadie, o quedó el socket de una ejecución que se cortó.
        #expect(bench.hook().finish().isPromptSilence)
        try FileManager.default.createDirectory(at: bench.paths.permissionsDir, withIntermediateDirectories: true)
        let stale = socket(AF_UNIX, SOCK_STREAM, 0)
        #expect(Self.address(bench.paths.permissionsDir.appendingPathComponent(PermissionDesk.socketName).path) { bind(stale, $0, $1) } == 0)
        close(stale)
        #expect(bench.hook().finish().isPromptSilence)
        try bench.start()
        // Colgada: recibe el pedido y no dice que lo tiene.
        var hook = bench.hook()
        let ask = try bench.ask()
        let hung = hook.finish()
        #expect(hung.result == CommandResult(status: 0) && (2...8).contains(hung.seconds))
        #expect(bench.next() == .ended(ask.id, delivered: false))
        // Lo suelta porque no se contesta desde ahí.
        hook = bench.hook()
        bench.desk.dismiss(try bench.ask().id)
        #expect(hook.finish().isPromptSilence)
        // Se cierra mientras espera.
        hook = bench.hook()
        bench.desk.hold(try bench.ask().id)
        bench.desk.stop()
        #expect(hook.finish().result == CommandResult(status: 0))
    }

    @Test("Si Claude deja de esperar, la app lo sabe y la respuesta ya no le llega a nadie")
    func hookKilled() throws {
        let bench = try Bench()
        try bench.start()
        let client = try #require(Client(bench))
        client.ask(id: UUID())
        let ask = try bench.ask()
        bench.desk.hold(ask.id)
        #expect(client.line() == "wait \(ask.id.uuidString)")
        client.hangUp()
        #expect(bench.next() == .ended(ask.id, delivered: false))
        bench.desk.answer(ask.id, allow: true)
        #expect(bench.next(timeout: 0.3) == nil)
    }

    @Test("La respuesta sale solo por la conexión que hizo ese pedido, una vez, y otro identificador no la recibe")
    func onlyItsOwn() throws {
        let bench = try Bench()
        try bench.start()
        let first = try #require(Client(bench)), second = try #require(Client(bench))
        first.ask(id: UUID())
        let one = try bench.ask()
        second.ask(id: UUID())
        let two = try bench.ask()
        // Repetir el identificador de otro no se le cuelga: se corta.
        let copy = try #require(Client(bench))
        copy.ask(id: one.id)
        #expect(copy.line() == nil)
        bench.desk.hold(one.id)
        bench.desk.hold(two.id)
        bench.desk.answer(UUID(), allow: true)
        bench.desk.answer(two.id, allow: true)
        bench.desk.answer(two.id, allow: false)
        #expect(second.line() == "wait \(two.id.uuidString)" && second.line() == "allow \(two.id.uuidString)")
        #expect(first.line() == "wait \(one.id.uuidString)")
        // Sin confirmar que la recibió, no se da por contestado.
        second.hangUp()
        #expect(bench.next() == .ended(two.id, delivered: false))
        bench.desk.answer(one.id, allow: false)
        #expect(first.line() == "deny \(one.id.uuidString)")
        first.send("ok \(one.id.uuidString)\n")
        #expect(bench.next() == .ended(one.id, delivered: true))
    }

    @Test("Lo que no es un pedido entero y bien armado se corta sin preguntar nada", arguments: [
        "hola\n", "hive-permission-1\tx\ty\tz\t2\n{}", "hive-permission-1\t$S\t$L\t$I\t99999999\n", "hive-permission-1\t$S\t$L\t$I\t2\nno",
        "hive-permission-1\t$S\t$L\t$I\t2\n{}de mas", "otro-saludo\t$S\t$L\t$I\t2\n{}", String(repeating: "x", count: 600),
    ])
    func garbage(_ text: String) throws {
        let bench = try Bench()
        try bench.start()
        let client = try #require(Client(bench))
        client.send(text.replacingOccurrences(of: "$S", with: bench.session.uuidString)
            .replacingOccurrences(of: "$L", with: bench.launch.uuidString).replacingOccurrences(of: "$I", with: UUID().uuidString))
        #expect(client.line() == nil)
        #expect(bench.next(timeout: 0.1) == nil)
    }

    @Test("Un pedido más grande que el límite ni se manda, y uno grande que entra llega entero")
    func size() throws {
        let bench = try Bench()
        try bench.start()
        func payload(_ size: Int) -> String { #"{"tool_name":"Bash","tool_input":{"command":"\#(String(repeating: "x", count: size))"}}"# }
        #expect(bench.hook(payload(PermissionBridge.sizeLimit)).finish().isPromptSilence)
        #expect(bench.next(timeout: 0.1) == nil)
        let hook = bench.hook(payload(PermissionBridge.sizeLimit - 100))
        let ask = try bench.ask()
        #expect(ask.payload["tool_input"]?["command"]?.string?.count == PermissionBridge.sizeLimit - 100)
        bench.desk.dismiss(ask.id)
        #expect(hook.finish().result == CommandResult(status: 0))
    }

    @Test("La carpeta y el socket son solo del usuario; un enlace o una dirección muy larga no se usan")
    func permissions() throws {
        let bench = try Bench()
        let folder = bench.paths.permissionsDir
        // Aunque haya quedado abierta para todos.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o777])
        try bench.start()
        func mode(_ url: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
        #expect(try mode(folder) == 0o700)
        #expect(try mode(folder.appendingPathComponent(PermissionDesk.socketName)) == 0o600)
        bench.desk.stop()
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(PermissionDesk.socketName).path))

        let link = TestTemp.root.appendingPathComponent("l" + UUID().uuidString.prefix(8))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        #expect(throws: PermissionDesk.Failure.unsafeFolder) { try PermissionDesk(folder: link).start { _ in } }
        let long = bench.dir.url.appendingPathComponent(String(repeating: "x", count: 90))
        #expect(throws: PermissionDesk.Failure.pathTooLong) { try PermissionDesk(folder: long).start { _ in } }
    }

    @Test("Los que esperan no pasan de un límite, y al cerrar se sueltan todos")
    func limits() throws {
        let bench = try Bench()
        try bench.start()
        var clients: [Client] = []
        for _ in 0..<32 {
            let client = try #require(Client(bench))
            client.ask(id: UUID())
            _ = try bench.ask()
            clients.append(client)
        }
        let extra = try #require(Client(bench))
        extra.ask(id: UUID())
        #expect(extra.line() == nil)
        bench.desk.stop()
        #expect(clients.allSatisfy { $0.line() == nil })
    }

    @Test("Si el sistema no tiene lugar para otra conexión, los que ya esperan se contestan igual y después vuelven a entrar pedidos")
    func noRoom() throws {
        let bench = try Bench(), room = Room()
        bench.desk.acceptConnection = { listening in
            let fd = accept(listening, nil, nil)
            guard fd >= 0, room.isFull else { return fd }
            // Lo que hace macOS con la que no entró.
            close(fd)
            errno = EMFILE
            return -1
        }
        try bench.start()
        let hook = bench.hook()
        let ask = try bench.ask()
        bench.desk.hold(ask.id)
        room.isFull = true
        let refused = try #require(Client(bench))
        #expect(refused.line() == nil)
        // El que esperaba no se enteró de nada.
        #expect(bench.next(timeout: 0.1) == nil)
        bench.desk.answer(ask.id, allow: true)
        #expect(bench.next() == .ended(ask.id, delivered: true))
        #expect(decision(hook.finish().result)?["decision"]?["behavior"] == "allow")
        room.isFull = false
        let late = bench.hook()
        let next = try bench.ask()
        bench.desk.hold(next.id)
        bench.desk.answer(next.id, allow: false)
        #expect(decision(late.finish().result)?["decision"]?["behavior"] == "deny")
        // Apagarlo mientras no recibe tampoco deja a nadie colgado.
        room.isFull = true
        #expect(try #require(Client(bench)).line() == nil)
        let waiting = try #require(Client(bench))
        bench.desk.stop()
        #expect(waiting.line() == nil)
    }

    /// Si el sistema se quedó sin lugar: lo decide el test.
    final class Room: @unchecked Sendable {
        private let lock = NSLock()
        private var full = false
        var isFull: Bool {
            get { lock.withLock { full } }
            set { lock.withLock { full = newValue } }
        }
    }

    @Test("Los ajustes de siempre no cambian: el hook que espera está solo en su versión aparte")
    func settings() throws {
        let bench = try Bench()
        func read(_ url: URL) throws -> JSONValue { try #require(JSONValue.parse(try Data(contentsOf: url))) }
        let paths = bench.paths
        let all = [paths.claudeSettings, paths.claudeSettingsWithUsage, paths.claudeReadOnlySettings, paths.claudeReadOnlySettingsWithUsage]
        #expect(Set(all.map(paths.answeringPermissions)).count == 4)
        for url in all {
            let plain = try read(url), answering = try read(paths.answeringPermissions(url))
            #expect(plain["hooks"]?["PermissionRequest"]?.array?.count == 1)
            let hooks = try #require(answering["hooks"]?["PermissionRequest"]?.array)
            // El que avisa sigue primero, igual que antes.
            #expect(hooks.count == 2 && hooks[0] == plain["hooks"]?["PermissionRequest"]?.array?[0])
            #expect(hooks[1] == ["matcher": "*", "hooks": [["type": "command", "command": #""${HIVE_PERMISSION_BIN:-true}""#, "timeout": .number(600)]]])
            // Todo lo demás es idéntico.
            var rest = try #require(answering.object), other = try #require(plain.object)
            #expect(rest["hooks"]?.object?.filter { $0.key != "PermissionRequest" } == other["hooks"]?.object?.filter { $0.key != "PermissionRequest" })
            rest["hooks"] = nil
            other["hooks"] = nil
            #expect(rest == other)
        }
        // La espera del hook entra en lo que le da Claude.
        #expect(PermissionBridge.answerTimeout + 3 + 3 < PermissionBridge.hookTimeout)
    }

    @Test("Afuera de Havebee, el hook no hace nada")
    func outside() throws {
        let bench = try Bench()
        try bench.start()
        #expect(bench.hook(environment: ["HIVE_PERMISSION_BIN": ""]).finish().isPromptSilence)
        #expect(bench.hook(environment: ["HIVE_SESSION_ID": ""]).finish().isPromptSilence)
        #expect(bench.next(timeout: 0.1) == nil)
    }

    static func address(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// Otro programa que se conecta: habla como quiere.
    final class Client {
        private let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        private let bench: Bench
        private var isOpen = true

        init?(_ bench: Bench) {
            self.bench = bench
            var timeout = timeval(tv_sec: 5, tv_usec: 0), on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            let path = bench.paths.permissionsDir.appendingPathComponent(PermissionDesk.socketName).path
            guard PermissionDeskTests.address(path, { connect(fd, $0, $1) }) == 0 else { return nil }
        }

        deinit { hangUp() }

        func ask(id: UUID) {
            send("\(PermissionDesk.greeting)\t\(bench.session.uuidString)\t\(bench.launch.uuidString)\t\(id.uuidString)\t2\n{}")
        }

        func send(_ text: String) { _ = text.withCString { write(fd, $0, strlen($0)) } }

        /// El próximo renglón, o nil si se cortó.
        func line() -> String? {
            var bytes: [UInt8] = [], byte: UInt8 = 0
            while read(fd, &byte, 1) == 1 {
                if byte == 10 { return String(decoding: bytes, as: UTF8.self) }
                bytes.append(byte)
            }
            return nil
        }

        func hangUp() {
            if isOpen { close(fd) }
            isOpen = false
        }
    }
}
