import CGuardian
import Foundation
@testable import HiveCore
import Testing

/// Una carpeta de dirección corta: las de los tests no entran en la de un socket.
private final class ShortDir {
    let url: URL

    init() {
        var template = Array("/tmp/hive-g.XXXXXX".utf8CString)
        url = URL(fileURLWithPath: String(cString: mkdtemp(&template)), isDirectory: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

/// Havebee en las pruebas: una terminal conectada al guardián y todo lo que le llegó.
@MainActor
private final class Client {
    private(set) var session: GuardianSession?
    private(set) var terminal: Int32 = -1
    private(set) var output: [UInt8] = []
    private(set) var sizes: [(offset: Int, size: TerminalSize)] = []
    private(set) var liveAt: Int?
    private(set) var ending: GuardianEnding?
    private(set) var lost: POSIXErrorCode?
    private(set) var connection: GuardianConnection!
    var text: String { String(decoding: output, as: UTF8.self) }
    var hasLine: Bool { output.last == 0x0A }

    init(trust: GuardianTrust = GuardianTrust(requirement: nil), patience: TimeInterval = 20) {
        connection = GuardianConnection(trust: trust, patience: patience) { [weak self] event in
            if let self { return receive(event) }
            if case .opened(_, let terminal?) = event { close(terminal) }
        }
    }

    deinit { if terminal >= 0 { close(terminal) } }

    private func receive(_ event: GuardianConnection.Event) {
        switch event {
        case .opened(let session, let terminal):
            self.session = session
            self.terminal = terminal ?? -1
        case .prologue(let bytes), .output(let bytes): output += bytes
        case .resized(let size): sizes.append((output.count, size))
        case .live: liveAt = output.count
        case .ended(let ending): self.ending = ending
        case .lost(let error):
            lost = error
            release()
        }
    }

    /// Mientras alguien tenga la terminal, el programa no se entera de que el guardián ya no está.
    private func release() {
        if terminal >= 0 { close(terminal) }
        terminal = -1
    }

    func type(_ text: String) {
        let bytes = Array(text.utf8)
        #expect(write(terminal, bytes, bytes.count) == bytes.count)
    }

    func eventually(_ timeout: TimeInterval = 20, _ condition: (Client) -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition(self) { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition(self)
    }
}

private extension Client {
    /// Un shell que espera órdenes.
    static func shell(_ bench: Bench, id: UUID, note: Data) -> Client {
        bench.run("-f", id: id, shell: ["/bin/zsh"], note: note)
    }
}

private final class Bench {
    let dir = ShortDir()
    let server: GuardianServer
    let idle = Flag()
    let alone = Flag()
    let address: String

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var isUp: Bool { count > 0 }
        var count: Int { lock.withLock { value } }
        func raise() { lock.withLock { value += 1 } }
    }

    init(trust: GuardianTrust = GuardianTrust(requirement: nil), _ change: (inout GuardianServer.Limits) -> Void = { _ in }) throws {
        address = dir.url.appendingPathComponent("a.sock").path
        var limits = GuardianServer.Limits()
        change(&limits)
        let idle = idle, alone = alone
        server = GuardianServer(listener: try GuardianSocket.listen(at: address), trust: trust, limits: limits, onAlone: { alone.raise() }) { idle.raise() }
        server.start()
    }

    deinit { server.stop() }

    var connect: @Sendable () throws -> Int32 { { [address] in try GuardianSocket.connect(to: address) } }
    var sessions: [GuardianSession] {
        get throws { try GuardianConnection.sessions(of: connect, trust: GuardianTrust(requirement: nil)) }
    }

    @MainActor
    func run(_ script: String, id: UUID = UUID(), shell: [String] = ["/bin/sh", "-c"], environment: [String] = ["PATH=/usr/bin:/bin"], directory: String = "/",
             size: TerminalSize = TerminalSize(columns: 80, rows: 24), note: Data? = nil, prologue: [UInt8] = []) -> Client {
        let client = Client()
        let program = GuardianRequest.Program(executable: shell[0], arguments: shell.dropFirst() + [script], environment: environment, directory: directory)
        client.connection.open(GuardianRequest(.start, id: id, program: program, size: size, note: note), prologue: prologue, connect: connect)
        return client
    }

    @MainActor
    func attach(_ id: UUID) -> Client {
        let client = Client()
        client.connection.open(GuardianRequest(.attach, id: id), connect: connect)
        return client
    }
}

@Suite("El guardián de las terminales")
@MainActor
struct GuardianTests {
    @Test("Abre un programa en su terminal, con su carpeta, su entorno y su tamaño, y dice cómo terminó")
    func runs() async throws {
        let bench = try Bench()
        let client = bench.run("pwd; echo \"$HOLA\"; stty size; tty >/dev/null && echo terminal; exit 7", environment: ["PATH=/usr/bin:/bin", "HOLA=qué tal"],
                               directory: "/usr/lib", size: TerminalSize(columns: 101, rows: 33), prologue: Array("antes\r\n".utf8))
        #expect(await client.eventually { $0.ending != nil })
        // Lo de antes ya lo puso Havebee: no se le repite.
        #expect(client.text == "/usr/lib\r\nqué tal\r\n33 101\r\nterminal\r\n" && client.session?.start == 7)
        let back = bench.attach(try #require(client.session?.id))
        #expect(await back.eventually { $0.ending != nil } && back.text == "antes\r\n" + client.text && back.session?.start == 0)
        #expect(client.ending == GuardianEnding(code: 7))
        #expect(client.sizes.first?.size == TerminalSize(columns: 101, rows: 33))
    }

    @Test("Un programa que no existe termina con 127, y uno cortado por una señal, sin código")
    func failures() async throws {
        let bench = try Bench()
        let missing = bench.run("", shell: ["/no/existe"])
        let killed = bench.run("kill -9 $$")
        #expect(await missing.eventually { $0.ending != nil } && missing.ending?.code == 127)
        #expect(await killed.eventually { $0.ending != nil } && killed.ending == GuardianEnding(code: nil))
    }

    @Test("Lo que escribís le llega derecho al programa, y el cambio de tamaño también")
    func input() async throws {
        let bench = try Bench()
        let client = bench.run("trap 'stty size' WINCH; stty -echo; echo listo; read a; echo \"leí $a\"; read b; echo \"y $b\"")
        #expect(await client.eventually { $0.text.contains("listo") })
        client.type("hola\n")
        #expect(await client.eventually { $0.text.contains("leí hola") })
        client.connection.resize(TerminalSize(columns: 132, rows: 50))
        #expect(await client.eventually { c in
            var size = winsize()
            return ioctl(c.terminal, TIOCGWINSZ, &size) == 0 && size.ws_col == 132 && size.ws_row == 50
        })
        client.type("chau\n")
        #expect(await client.eventually { $0.text.contains("y chau") && $0.ending != nil })
    }

    @Test("Si Havebee se va, el programa sigue; cuando vuelve, está todo, y también cómo terminó")
    func survives() async throws {
        let bench = try Bench()
        let id = UUID()
        let first = bench.run("echo uno; while [ ! -e \"$SENAL\" ]; do sleep 0.02; done; echo dos; exit 3", id: id,
                              environment: ["PATH=/usr/bin:/bin", "SENAL=\(bench.dir.url.path)/seguir"], note: Data("nota".utf8))
        #expect(await first.eventually { $0.text.contains("uno") })
        first.connection.note(Data("otra nota".utf8))
        first.connection.flush()
        first.connection.close()
        #expect(try bench.sessions.map(\.id) == [id])
        #expect(try bench.sessions.first?.ending == nil)
        try Data().write(to: bench.dir.url.appendingPathComponent("seguir"))
        #expect(await first.eventually { _ in (try? bench.sessions.first?.ending) != nil })
        #expect(first.text == "uno\r\n" && first.lost == nil)

        let back = bench.attach(id)
        #expect(await back.eventually { $0.ending != nil })
        #expect(back.text == "uno\r\ndos\r\n" && back.ending?.code == 3 && back.liveAt == back.output.count)
        #expect(back.session?.note == Data("otra nota".utf8) && back.terminal == -1)
        back.connection.forget()
        #expect(await back.eventually { _ in (try? bench.sessions.isEmpty) == true })
    }

    @Test("Cortando la conexión muchas veces en cualquier momento no se pierde ni se repite nada")
    func cuts() async throws {
        let bench = try Bench()
        let id = UUID()
        let count = 200_000
        var client = bench.run("i=0; while [ $i -lt \(count) ]; do echo \"renglón $i\"; i=$((i+1)); done", id: id)
        var cuts = 0
        var generator = SystemRandomNumberGenerator()
        while client.ending == nil, cuts < 400 {
            try await Task.sleep(for: .microseconds(Int.random(in: 0...6000, using: &generator)))
            guard client.ending == nil else { break }
            client.connection.close()
            client = bench.attach(id)
            cuts += 1
        }
        #expect(await client.eventually(60) { $0.ending != nil })
        let expected = (0..<count).map { "renglón \($0)\r\n" }.joined()
        // Con la terminal llena, macOS a veces repite el retorno de carro («\\r\\r\\n»); pasa igual sin el guardián.
        let whole = client.text.replacingOccurrences(of: "\r\r\n", with: "\r\n") == expected
        let same = zip(client.output, expected.utf8).prefix { $0 == $1 }.count
        #expect(whole, "\(cuts) cortes; de \(expected.utf8.count) bytes llegaron \(client.output.count), iguales hasta \(same): \(String(decoding: client.output.dropFirst(max(same - 40, 0)).prefix(120), as: UTF8.self).debugDescription), inicio \(client.session?.start ?? -1), final \(String(describing: client.ending))")
        #expect(cuts > 10)
    }

    @Test("Lo que salió con cada tamaño vuelve con su tamaño")
    func replaysSizes() async throws {
        let bench = try Bench()
        let id = UUID()
        let first = bench.run("stty -echo; printf a; read x; printf b; read x; printf c; read x", id: id)
        #expect(await first.eventually { $0.text == "a" })
        first.connection.resize(TerminalSize(columns: 100, rows: 30))
        first.connection.flush()
        #expect(await first.eventually { c in
            var size = winsize()
            return ioctl(c.terminal, TIOCGWINSZ, &size) == 0 && size.ws_col == 100
        })
        first.type("\n")
        #expect(await first.eventually { $0.text == "ab" })
        let second = bench.attach(id)
        #expect(await second.eventually { $0.liveAt == 2 })
        #expect(second.sizes.map(\.offset) == [0, 1] && second.sizes.map(\.size.columns) == [80, 100])
        // Al entrar otra Havebee, la anterior se queda sin la terminal.
        #expect(await first.eventually { $0.lost != nil })
        second.type("\n\n")
        #expect(await second.eventually { $0.ending != nil } && second.text == "abc")
    }

    @Test("De una sesión muy larga vuelve lo último, con la terminal como estaba")
    func trimmed() async throws {
        let bench = try Bench { $0.log = 64 << 10; $0.lag = 16 << 10 }
        let id = UUID()
        let first = bench.run("printf '\\033[?2004h'; i=0; while [ $i -lt 20000 ]; do echo \"renglón $i\"; i=$((i+1)); done; echo fin; read x", id: id)
        #expect(await first.eventually { $0.text.hasSuffix("fin\r\n") })
        #expect(first.text.contains("renglón 0\r\n") && first.text.components(separatedBy: "\r\n").count == 20_002)
        let back = bench.attach(id)
        #expect(await back.eventually { $0.liveAt != nil })
        #expect(back.output.count <= 80 << 10)
        #expect((back.session?.start ?? 0) > 0)
        #expect(back.text.hasPrefix("\u{1B}[?2004hrenglón ") && back.text.hasSuffix("renglón 19999\r\nfin\r\n"))
        back.type("\n")
        #expect(await back.eventually { $0.ending != nil })
    }

    @Test("Si Havebee no llega a leer, el programa espera en lugar de juntarse sin fin")
    func waits() async throws {
        let bench = try Bench { $0.lag = 64 << 10 }
        let id = UUID()
        let socket = try bench.connect()
        defer { close(socket) }
        let program = GuardianRequest.Program(executable: "/bin/sh", arguments: ["-c", "i=0; while :; do i=$((i+1)); echo $i > \"$CUENTA\"; printf '%01000d\\n' 0; done"],
                                              environment: ["PATH=/usr/bin:/bin", "CUENTA=\(bench.dir.url.path)/cuenta"], directory: "/")
        try GuardianSocket.sendAll(try Self.proof(on: socket) + GuardianMessage.request.framed(json: GuardianRequest(.start, id: id, program: program)), to: socket)
        func written() -> Int { Int((try? String(contentsOf: bench.dir.url.appendingPathComponent("cuenta"), encoding: .utf8))?.trimmingCharacters(in: .newlines) ?? "") ?? 0 }
        var before = -1
        var still = 0
        for _ in 0..<400 where still < 20 {
            try await Task.sleep(for: .milliseconds(20))
            let now = written()
            still = now == before && now > 0 ? still + 1 : 0
            before = now
        }
        // Frenado, y con poco más que lo que entra en el camino.
        #expect(still >= 20 && before < 2000, "\(before)")
        // Si se va, sigue.
        shutdown(socket, SHUT_RDWR)
        for _ in 0..<400 where written() < before + 2000 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(written() >= before + 2000)
        let back = bench.attach(id)
        #expect(await back.eventually { $0.session != nil })
        back.connection.finish(GuardianFinish(grace: 0.2))
        #expect(await back.eventually { $0.ending != nil })
    }

    @Test("Cierra también lo que no se quiere cerrar, aunque Havebee ya no esté")
    func finishes() async throws {
        let bench = try Bench()
        let id = UUID()
        let stubborn = bench.run("trap '' TERM HUP; echo listo; while :; do sleep 0.05; done", id: id)
        #expect(await stubborn.eventually { $0.text.contains("listo") })
        let pid = try #require(stubborn.session?.pid)
        stubborn.connection.finish(GuardianFinish(grace: 0.3))
        stubborn.connection.flush()
        stubborn.connection.close()
        #expect(await stubborn.eventually { _ in kill(pid, 0) != 0 })
        #expect(try bench.sessions.first?.ending == GuardianEnding(code: nil))
        // Un shell de verdad ignora el primer aviso, pero no el de cerrar la ventana.
        let shell = bench.run("", shell: ["/bin/zsh", "-f", "-i", "-s"])
        #expect(await shell.eventually { !$0.output.isEmpty })
        shell.connection.finish(GuardianFinish(grace: 3))
        #expect(await shell.eventually(2.5) { $0.ending != nil })
    }

    @Test("Lo que se corta al salir figura cerrándose hasta que termina, y no se puede volver")
    func forgetsWhatWasCut() async throws {
        let bench = try Bench()
        let slow = bench.run("trap 'sleep 0.4; exit 0' TERM; echo listo; while :; do sleep 0.02; done")
        #expect(await slow.eventually { !$0.output.isEmpty })
        let pid = try #require(try bench.sessions.first?.pid)
        slow.connection.finish(GuardianFinish(grace: 3, letsItSave: true, forgets: true))
        #expect(await slow.eventually { _ in (try? bench.sessions.first?.isClosing) == true })
        #expect(kill(pid, 0) == 0)
        let late = bench.attach(try #require(slow.session?.id))
        #expect(await late.eventually { $0.lost == .ESRCH })
        #expect(await slow.eventually { _ in (try? bench.sessions.isEmpty) == true && kill(pid, 0) != 0 })
        // Havebee de antes no lo manda.
        let old = try JSONDecoder().decode(GuardianFinish.self, from: Data(#"{"grace":1,"letsItSave":true}"#.utf8))
        #expect(old == GuardianFinish(grace: 1, letsItSave: true) || old.forgets == nil)
    }

    @Test("Le llega que lo cierre aunque Havebee se vaya enseguida y el programa no pare de escribir")
    func finishesWhileWriting() async throws {
        let bench = try Bench()
        for _ in 0..<20 {
            let client = bench.run("trap '' HUP; while :; do echo sigo; done")
            // A veces ya abrió y a veces todavía no.
            if Bool.random() { #expect(await client.eventually { !$0.output.isEmpty }) }
            client.connection.finish(GuardianFinish(grace: 0.2))
            client.connection.flush()
            client.connection.close()
        }
        let probe = Client()
        #expect(await probe.eventually { _ in (try? bench.sessions.allSatisfy { $0.ending != nil }) == true })
        #expect(try bench.sessions.count == 20)
    }

    @Test("Lo que un programa deja corriendo no demora saber que terminó")
    func leftovers() async throws {
        let bench = try Bench { $0.drain = 0.1 }
        let client = bench.run("(trap '' HUP; sleep 5) & echo hecho")
        let start = Date()
        #expect(await client.eventually { $0.ending != nil })
        #expect(client.text == "hecho\r\n" && client.ending?.code == 0 && Date().timeIntervalSince(start) < 4)
    }

    @Test("Se va cuando no queda nada que cuidar, y no antes")
    func leaves() async throws {
        let bench = try Bench { $0.idle = 0.2 }
        let client = bench.run("read x")
        #expect(await client.eventually { $0.session != nil })
        client.connection.close()
        try await Task.sleep(for: .milliseconds(500))
        #expect(!bench.idle.isUp)
        let back = bench.attach(try #require(client.session?.id))
        #expect(await back.eventually { $0.terminal >= 0 })
        back.type("\n")
        #expect(await back.eventually { $0.ending != nil })
        try await Task.sleep(for: .milliseconds(400))
        #expect(!bench.idle.isUp)
        back.connection.forget()
        #expect(await back.eventually { _ in bench.idle.isUp })
    }

    @Test("Avisa una vez que lo que corre quedó solo, y no si Havebee vuelve enseguida o si se cortó todo")
    func alone() async throws {
        let bench = try Bench { $0.alone = 0.15 }
        let client = bench.run("echo listo; read x")
        #expect(await client.eventually { $0.hasLine })
        let id = try #require(client.session?.id)
        // Un reinicio: se va y vuelve.
        client.connection.close()
        let back = bench.attach(id)
        #expect(await back.eventually { $0.liveAt != nil })
        try await Task.sleep(for: .milliseconds(300))
        #expect(!bench.alone.isUp)
        back.connection.close()
        #expect(await back.eventually { _ in bench.alone.isUp })
        // El ícono pregunta todo el tiempo: eso no lo vuelve a poner.
        for _ in 0..<5 {
            _ = try bench.sessions
            try await Task.sleep(for: .milliseconds(80))
        }
        #expect(bench.alone.count == 1)
        let last = bench.attach(id)
        #expect(await last.eventually { $0.liveAt != nil })
        last.connection.finish(GuardianFinish(grace: 0.1, forgets: true))
        last.connection.close()
        try await Task.sleep(for: .milliseconds(300))
        #expect(bench.alone.count == 1)
    }

    @Test("La firma que acepta: la de Havebee y la de su ícono, del mismo dueño")
    func requirement() throws {
        let rule = GuardianTrust.requirement(for: "com.lucianosanchez.hive", team: "ABC")
        #expect(rule == GuardianTrust.requirement(for: "com.lucianosanchez.hive.menu", team: "ABC"))
        #expect(rule.contains("(identifier \"com.lucianosanchez.hive\" or identifier \"com.lucianosanchez.hive.menu\") and certificate leaf[subject.OU] = \"ABC\""))
        var parsed: SecRequirement?
        #expect(SecRequirementCreateWithString(rule as CFString, [], &parsed) == errSecSuccess)
    }

    @Test("El ícono sabe qué trabaja y qué te espera, por la nota de Havebee y lo que avisan los agentes")
    func watches() async throws {
        let bench = try Bench()
        let events = bench.dir.url.appendingPathComponent("events", isDirectory: true)
        try FileManager.default.createDirectory(at: events, withIntermediateDirectories: true)
        func note(_ title: String, _ session: String?) -> Data {
            Data((#"{"label":"\#(title)""# + (session.map { #","session":{"id":"\#(UUID().uuidString)",\#($0)}"# } ?? #","command":{"name":"npm"}"#) + "}").utf8)
        }
        let claude = UUID(), codex = UUID(), command = UUID(), idle = UUID(), busy = UUID(), done = UUID()
        let clients = [
            bench.run("read x", id: claude, note: note("Deploy", #""kind":"claude","status":{"working":{}}"#)),
            bench.run("read x", id: codex, note: note("Arreglo", #""kind":"codex","status":{"working":{}}"#)),
            bench.run("read x", id: command, note: note("Servidor", nil)),
            bench.run("PS1='$ '; echo listo", id: done, note: note("Terminado", nil)),
        ]
        let shells = [
            Client.shell(bench, id: idle, note: note("Quieta", #""kind":"shell","status":{"idle":{}}"#)),
            Client.shell(bench, id: busy, note: note("Tests", #""kind":"shell","status":{"idle":{}}"#)),
        ]
        for client in clients.dropLast() + shells { #expect(await client.eventually { $0.terminal >= 0 }) }
        #expect(await clients[3].eventually { $0.ending != nil })
        shells[1].type("cat\n")
        let watch = GuardedWatch(trust: GuardianTrust(requirement: nil), running: { [connect = bench.connect] in [connect] }, events: events)
        func states() -> [String: GuardedWork.State] { Dictionary(uniqueKeysWithValues: (watch.works() ?? []).map { ($0.name, $0.state) }) }
        let start: [String: GuardedWork.State] = ["Deploy": .working, "Arreglo": .working, "Servidor": .working, "Quieta": .waiting, "Tests": .working]
        #expect(await clients[0].eventually { _ in states() == start }, "\(states())")

        var count = 0
        func hook(_ source: String, _ name: String, _ launch: UUID, _ payload: String) throws {
            count += 1
            try "\(UUID().uuidString)\t\(source)\t\(name)\t\(launch.uuidString)\n\(payload)".write(to: events.appendingPathComponent("\(count).evt"), atomically: true, encoding: .utf8)
        }
        try hook("claude", "PermissionRequest", claude, #"{"tool_name":"Bash","tool_input":{"command":"ls"}}"#)
        #expect(states()["Deploy"] == .waiting)
        try hook("claude", "PostToolUse", claude, #"{"tool_name":"Bash","tool_input":{"command":"ls"}}"#)
        #expect(states()["Deploy"] == .working)
        try hook("claude", "Stop", claude, "{}")
        try hook("codex", "notify", codex, #"{"type":"agent-turn-complete","thread-id":"t","last-assistant-message":"listo"}"#)
        try hook("claude", "Stop", UUID(), "{}")
        let works = try #require(watch.works())
        #expect(works.filter(\.isAgent).map(\.name) == ["Arreglo", "Deploy"])
        #expect(works.map(\.name) == ["Arreglo", "Deploy", "Quieta", "Servidor", "Tests"] && works.map(\.state) == [.waiting, .waiting, .waiting, .working, .working])
        #expect(GuardedWork.summary(works) == "2 trabajando · 3 te esperan")
        #expect(GuardedWork.summary([works[0]]) == "1 te espera" && GuardedWork.summary([works[4]]) == "1 trabajando")
        // Son para Havebee: siguen ahí.
        #expect(try FileManager.default.contentsOfDirectory(atPath: events.path).count == 5)
    }

    @Test("Un ícono por carpeta, y «Cortar todo» no deja nada")
    func menuPlace() async throws {
        let bench = try Bench()
        let client = bench.run("trap 'exit 4' TERM; echo listo; while :; do sleep 0.02; done")
        #expect(await client.eventually { $0.hasLine })
        let pid = try #require(client.session?.pid)
        client.connection.close()
        let trust = GuardianTrust(requirement: nil)
        var first = GuardianPlace(directory: bench.dir.url, trust: trust)
        #expect(first != nil && GuardianPlace(directory: bench.dir.url, trust: trust) == nil)
        #expect(GuardianPlace.isWatched(bench.dir.url))
        var works: [GuardedWork] = []
        first?.read { works = $0 ?? [] }
        #expect(await client.eventually { _ in !works.isEmpty })
        first?.finish(works)
        #expect(await client.eventually { _ in (try? bench.sessions.isEmpty) == true && kill(pid, 0) != 0 })
        first = nil
        #expect(await client.eventually { _ in GuardianPlace(directory: bench.dir.url, trust: trust) != nil })
        #expect(await client.eventually { _ in !GuardianPlace.isWatched(bench.dir.url) })
    }

    @Test("Al cortar una Terminal se corta también lo que dejó corriendo de fondo")
    func cutsBackgroundJobs() async throws {
        let bench = try Bench()
        let shell = bench.run("", shell: ["/bin/zsh", "-f", "-i", "-s"])
        #expect(await shell.eventually { !$0.output.isEmpty })
        shell.type("sleep 97 &\necho pid=$!=\n")
        #expect(await shell.eventually { $0.text.contains(/pid=\d+=/) })
        let job = try #require(shell.text.firstMatch(of: /pid=(\d+)=/).flatMap { Int32($0.1) })
        shell.connection.close()
        GuardianConnection.discard(try #require(shell.session?.id), letsItSave: false, trust: GuardianTrust(requirement: nil), connect: bench.connect)
        #expect(await shell.eventually { _ in (try? bench.sessions.isEmpty) == true })
        #expect(await shell.eventually { _ in kill(job, 0) != 0 })
        kill(job, SIGKILL)
    }

    @Test("Si el ícono ya no está, se vuelve a avisar mientras algo siga solo")
    func remindsAlone() async throws {
        let bench = try Bench { $0.alone = 0.05; $0.reminder = 0.05 }
        let client = bench.run("echo listo; read x")
        #expect(await client.eventually { $0.hasLine })
        let id = try #require(client.session?.id)
        client.connection.close()
        #expect(await client.eventually { _ in bench.alone.count >= 3 })
        let back = bench.attach(id)
        #expect(await back.eventually { $0.liveAt != nil })
        let count = bench.alone.count
        try await Task.sleep(for: .milliseconds(200))
        #expect(bench.alone.count == count)
    }

    /// Lo que hay que contestarle al saludo del guardián.
    private static func proof(on socket: Int32) throws -> Data {
        var hello = [UInt8](repeating: 0, count: 64)
        let count = read(socket, &hello, hello.count)
        try #require(count == GuardianMessage.headerLength + 16 && hello[0] == GuardianMessage.challenge.rawValue)
        return GuardianMessage.proof.framed(hello[GuardianMessage.headerLength..<count])
    }

    /// Un pedido escrito a mano, de abrir un programa que deja una marca.
    private func forged(_ bench: Bench, on socket: Int32) throws -> (proof: Data, request: Data, mark: String) {
        let proof = try Self.proof(on: socket)
        let mark = bench.dir.url.appendingPathComponent(UUID().uuidString).path
        let program = GuardianRequest.Program(executable: "/usr/bin/touch", arguments: [mark], environment: [], directory: "/")
        return (proof, GuardianMessage.request.framed(json: GuardianRequest(.start, id: UUID(), program: program)), mark)
    }

    @Test("Un pedido vale solo si es de quien se conectó y sigue ahí")
    func forgedRequests() async throws {
        let bench = try Bench()
        /// Si el guardián cortó la conexión sin contestar nada más.
        func isCut(_ socket: Int32) -> Bool {
            GuardianSocket.limit(socket, reading: 10)
            var byte: UInt8 = 0
            return read(socket, &byte, 1) == 0
        }
        // Lo escribió antes de saber con quién hablaba: así llega el de un programa que después se hace pasar por otro.
        for early in [true, false] {
            let socket = try bench.connect()
            defer { close(socket) }
            let (proof, request, mark) = try forged(bench, on: socket)
            try GuardianSocket.sendAll(early ? request + proof : proof + request + request, to: socket)
            #expect(isCut(socket) && !FileManager.default.fileExists(atPath: mark))
        }
        // Lo escribe otro proceso, con el mismo socket.
        let socket = try bench.connect()
        defer { close(socket) }
        let (proof, request, mark) = try forged(bench, on: socket)
        let input = Pipe(), other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/cat")
        other.standardInput = input
        other.standardOutput = FileHandle(fileDescriptor: dup(socket), closeOnDealloc: true)
        try other.run()
        input.fileHandleForWriting.write(proof + request)
        #expect(isCut(socket) && !FileManager.default.fileExists(atPath: mark))
        try input.fileHandleForWriting.close()
        other.waitUntilExit()
        #expect(try bench.sessions.isEmpty)
        // El de siempre, sí.
        let mine = try bench.connect()
        defer { close(mine) }
        let good = try forged(bench, on: mine)
        try GuardianSocket.sendAll(good.proof + good.request, to: mine)
        let probe = Client()
        #expect(await probe.eventually { _ in FileManager.default.fileExists(atPath: good.mark) })
    }

    @Test("Con el guardián colgado no se espera para siempre, y lo que no se llegó a pedir no se abre después")
    func hung() async throws {
        let dir = ShortDir()
        let address = dir.url.appendingPathComponent("a.sock").path
        let listener = try GuardianSocket.listen(at: address)
        let connect: @Sendable () throws -> Int32 = { try GuardianSocket.connect(to: address) }
        let trust = GuardianTrust(requirement: nil)
        #expect(throws: POSIXError(.ETIMEDOUT)) { try GuardianConnection.sessions(of: connect, trust: trust, timeout: 0.1) }
        #expect(GuardedWatch(trust: trust, running: { [connect] }, events: dir.url).works() == nil)
        let client = Client(patience: 0.2)
        let start = Date()
        client.connection.open(GuardianRequest(.start, id: UUID(), program: .init(executable: "/bin/cat", arguments: [], environment: [], directory: "/")), connect: connect)
        client.connection.finish(GuardianFinish())
        #expect(await client.eventually { $0.lost == .ETIMEDOUT })
        client.connection.flush(patience: 0.2)
        #expect(Date().timeIntervalSince(start) < 10)
        // Se despierta: atiende lo que tenía esperando, y no abre nada.
        let server = GuardianServer(listener: listener, trust: trust) {}
        server.start()
        defer { server.stop() }
        #expect(try GuardianConnection.sessions(of: connect, trust: trust, timeout: 10).isEmpty)
    }

    @Test("No le hace caso a quien no es Havebee, ni a lo que no entiende")
    func distrusts() async throws {
        let strict = try Bench(trust: GuardianTrust(requirement: "anchor apple generic and identifier \"com.lucianosanchez.hive\""))
        let stranger = strict.run("echo entré")
        #expect(await stranger.eventually { $0.lost != nil })
        #expect(stranger.session == nil && stranger.output.isEmpty)

        let bench = try Bench()
        // Y Havebee tampoco a un guardián que no es el suyo.
        let wary = Client(trust: GuardianTrust(requirement: "anchor apple generic and identifier \"com.lucianosanchez.hive\""))
        wary.connection.open(GuardianRequest(.start, id: UUID(), program: .init(executable: "/bin/cat", arguments: [], environment: [], directory: "/")), connect: bench.connect)
        #expect(await wary.eventually { $0.lost == .EPERM })
        let unknown = bench.attach(UUID())
        #expect(await unknown.eventually { $0.lost == .ESRCH })
        let garbled = try bench.connect()
        defer { close(garbled) }
        try GuardianSocket.sendAll(try Self.proof(on: garbled) + Data(repeating: 0xFF, count: 64), to: garbled)
        var byte: UInt8 = 0
        #expect(read(garbled, &byte, 1) <= 0)
        // Lo que alcanzó a abrir el otro no queda.
        #expect(try bench.sessions.isEmpty)
    }
}

/// El programa del guardián, que queda al lado de las pruebas al compilar.
private let hiveHost: URL? = {
    var info = Dl_info()
    guard dladdr(#dsohandle, &info) != 0, let name = info.dli_fname else { return nil }
    var folder = URL(fileURLWithPath: String(cString: name))
    while folder.path != "/" {
        folder.deleteLastPathComponent()
        let program = folder.appendingPathComponent("hive-host")
        if FileManager.default.isExecutableFile(atPath: program.path) { return program }
    }
    return nil
}()

/// El de verdad: otro programa, que sigue solo.
@Suite("El guardián como programa aparte")
@MainActor
struct GuardianProgramTests {
    private func host(in dir: ShortDir, idle: String = "0.3") throws -> GuardianHost {
        let package = dir.url.appendingPathComponent("app/guardian.bundle/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: try #require(hiveHost), to: package.appendingPathComponent("hive-host"))
        var host = try #require(GuardianHost(source: dir.url.appendingPathComponent("app/guardian.bundle"), directory: dir.url.appendingPathComponent("g"), trust: GuardianTrust(requirement: nil)))
        host.environment = ["HIVE_HOST_IDLE": idle, "HIVE_HOST_ALONE": "0.2"]
        return host
    }

    @Test("Cuando Havebee no vuelve, abre el ícono desde su copia y le dice dónde está todo")
    func opensMenu() async throws {
        let dir = ShortDir()
        // Un ícono de mentira, que anota con qué lo abrieron.
        let menu = dir.url.appendingPathComponent("app/menu.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: menu, withIntermediateDirectories: true)
        let program = menu.appendingPathComponent("havebee-menu")
        try "#!/bin/sh\nprintf '%s\\n' \"$0\" \"$@\" > \(dir.url.path)/abierto.tmp; mv \(dir.url.path)/abierto.tmp \(dir.url.path)/abierto\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let host = try host(in: dir)
        let client = Client(trust: host.trust)
        client.connection.open(GuardianRequest(.start, id: UUID(), program: .init(executable: "/bin/sh", arguments: ["-c", "echo $PPID; exec cat"], environment: [], directory: "/")), connect: { try host.connect() })
        #expect(await client.eventually { $0.hasLine })
        let pid = try #require(Int32(client.text.trimmingCharacters(in: .whitespacesAndNewlines)))
        let opened = dir.url.appendingPathComponent("abierto")
        try await Task.sleep(for: .milliseconds(400))
        #expect(!FileManager.default.fileExists(atPath: opened.path))
        client.connection.close()
        #expect(await client.eventually { _ in FileManager.default.fileExists(atPath: opened.path) })
        let lines = try String(contentsOf: opened, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.prefix(2) == ["\(dir.url.path)/g/\(host.version)/menu.app/Contents/MacOS/havebee-menu", "\(dir.url.path)/g"] && lines.count == 3, "\(lines)")
        let back = Client(trust: host.trust)
        back.connection.open(GuardianRequest(.attach, id: client.session?.id), connect: try #require(host.running().first))
        back.connection.finish(GuardianFinish(grace: 0.2, forgets: true))
        #expect(await back.eventually { $0.ending != nil })
        back.connection.close()
        #expect(await back.eventually(5) { _ in kill(pid, 0) != 0 })
    }

    @Test("Se abre solo, uno para todas, atiende desde su copia y se va cuando no queda nada")
    func lifecycle() async throws {
        let dir = ShortDir()
        let host = try host(in: dir)
        #expect(host.running().isEmpty)
        // Varias a la vez: un solo guardián.
        let clients = (0..<6).map { _ in Client(trust: host.trust) }
        for client in clients {
            client.connection.open(GuardianRequest(.start, id: UUID(), program: .init(executable: "/bin/sh", arguments: ["-c", "echo $PPID; read x; echo $PPID"], environment: [], directory: "/")),
                                   connect: { try host.connect() })
        }
        for client in clients { #expect(await client.eventually { $0.hasLine }) }
        let guardians = Set(clients.map(\.text))
        #expect(guardians.count == 1)
        let pid = try #require(Int32(guardians.first!.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(getsid(pid) == pid)
        // Se borra la app: lo que corre no se entera.
        try FileManager.default.removeItem(at: dir.url.appendingPathComponent("app"))
        for client in clients { client.connection.close() }
        #expect(host.running().count == 1)
        host.removeUnused()
        let connect = try #require(host.running().first)
        #expect(try GuardianConnection.sessions(of: connect, trust: host.trust).count == 6)
        for client in clients {
            let back = Client(trust: host.trust)
            back.connection.open(GuardianRequest(.attach, id: client.session?.id), connect: connect)
            #expect(await back.eventually { $0.terminal >= 0 })
            back.type("\n")
            #expect(await back.eventually { $0.ending != nil } && back.text.contains("\(pid)\r\n\r\n\(pid)\r\n"), "\(back.text)")
            back.connection.forget()
        }
        #expect(await clients[0].eventually { _ in kill(pid, 0) != 0 })
        #expect(host.running().isEmpty && !FileManager.default.fileExists(atPath: dir.url.appendingPathComponent("g/\(host.version).sock").path))
    }

    @Test("Si lo cortan a la fuerza, la próxima terminal abre otro")
    func crashes() async throws {
        let dir = ShortDir()
        let host = try host(in: dir)
        let request = { GuardianRequest(.start, id: UUID(), program: .init(executable: "/bin/sh", arguments: ["-c", "echo $PPID; exec cat"], environment: [], directory: "/")) }
        let first = Client(trust: host.trust)
        first.connection.open(request(), connect: { try host.connect() })
        #expect(await first.eventually { $0.hasLine })
        let pid = try #require(Int32(first.text.trimmingCharacters(in: .whitespacesAndNewlines)))
        kill(pid, SIGKILL)
        #expect(await first.eventually { $0.lost != nil })
        // Sin su guardián, la terminal se cierra: el programa no queda suelto.
        let orphan = try #require(first.session?.pid)
        #expect(await first.eventually { _ in kill(orphan, 0) != 0 })
        let second = Client(trust: host.trust)
        second.connection.open(request(), connect: { try host.connect() })
        #expect(await second.eventually { $0.hasLine } && second.text != first.text)
        second.connection.finish(GuardianFinish(grace: 0.2))
        #expect(await second.eventually { $0.ending != nil })
        second.connection.forget()
    }

    @Test("Los programas no heredan nada del guardián: ni sus conexiones ni las terminales de otros")
    func inheritsNothing() async throws {
        let dir = ShortDir()
        let host = try host(in: dir)
        func run(_ script: String) -> Client {
            let client = Client(trust: host.trust)
            client.connection.open(GuardianRequest(.start, id: UUID(), program: .init(executable: "/bin/sh", arguments: ["-c", script], environment: ["PATH=/usr/bin:/bin"], directory: "/")),
                                   connect: { try host.connect() })
            return client
        }
        let other = run("read x")
        #expect(await other.eventually { $0.terminal >= 0 })
        let client = run("ls -1 /dev/fd; env | cut -d= -f1")
        #expect(await client.eventually { $0.ending != nil })
        // 0, 1, 2 y los que abre `ls` para mirar, como en cualquier shell. Del entorno, solo lo que pone el propio shell.
        #expect(client.text.components(separatedBy: "\r\n").compactMap(Int.init).allSatisfy { $0 < 5 }, "\(client.text)")
        #expect(!client.text.contains("HIVE_HOST_IDLE") && !client.text.contains("HOME"))
        other.connection.finish(GuardianFinish(grace: 0.2))
        #expect(await other.eventually { $0.ending != nil })
    }

    @Test("Al salir de tu sesión de macOS cierra todo antes de irse")
    func signsOut() async throws {
        let dir = ShortDir()
        let host = try host(in: dir, idle: "30")
        let client = Client(trust: host.trust)
        client.connection.open(GuardianRequest(.start, id: UUID(), program: .init(executable: "/bin/sh", arguments: ["-c", "trap 'echo guardé; exit 5' TERM; echo $PPID; while :; do sleep 0.05; done"], environment: ["PATH=/bin"], directory: "/")),
                               connect: { try host.connect() })
        #expect(await client.eventually { $0.hasLine })
        let pid = try #require(Int32(client.text.trimmingCharacters(in: .whitespacesAndNewlines)))
        kill(pid, SIGTERM)
        #expect(await client.eventually { $0.ending?.code == 5 } && client.text.contains("guardé"))
        #expect(await client.eventually { _ in kill(pid, 0) != 0 } && host.running().isEmpty)
    }

    @Test("Las copias de versiones que ya no cuidan nada se borran; las que siguen trabajando, no")
    func cleans() throws {
        let dir = ShortDir()
        let host = try host(in: dir)
        let folder = dir.url.appendingPathComponent("g")
        for name in ["vieja/guardian.bundle", "activa/guardian.bundle"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let live = try GuardianSocket.listen(at: folder.appendingPathComponent("activa.sock").path)
        defer { close(live) }
        close(try GuardianSocket.listen(at: folder.appendingPathComponent("vieja.sock").path))
        host.removeUnused()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["activa", "activa.sock"])
    }
}
