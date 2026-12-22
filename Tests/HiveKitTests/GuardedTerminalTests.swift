import AppKit
import Foundation
@testable import HiveCore
import Testing
@testable import HiveKit

/// Una terminal a cargo de un guardián, que se puede soltar y volver a armar.
@MainActor
private final class Guarded {
    let bench: GuardianBench
    let id = UUID()
    private(set) var view: HiveTerminalView
    private(set) var ended: [Int32?] = []
    private var events: TerminalEvents?
    var answers: [UInt8] = []
    private(set) var copied: [String] = []
    private(set) var signals: [AgentSignal] = []
    /// Lo último que se le había escuchado al cerrar.
    private(set) var known: AgentSignal.State?

    init(_ script: String, agent: Bool = false, size: NSSize = NSSize(width: 700, height: 300), restoring history: [HistoryEntry] = [],
         change: (inout GuardianServer.Limits) -> Void = { _ in }) throws {
        _ = NSApplication.shared
        bench = try GuardianBench(change)
        view = HiveTerminalView(frame: NSRect(origin: .zero, size: size), scrollback: 10_000)
        listen(agent)
        view.keeper = .init(access: bench.access, id: id, note: nil)
        view.restoreHistory(history, agent: .claude)
        view.startProcess(executable: "/bin/sh", args: ["-c", script], environment: ["PATH=/usr/bin:/bin", "TERM=xterm-256color", "D=\(bench.dir.path)"], currentDirectory: "/")
    }

    private func listen(_ agent: Bool) {
        view.preservesScrollbackOnClear = agent
        let events = TerminalEvents(onSignal: { [weak self] _, signal in self?.signals.append(signal) }, onExit: { [weak self] _, code in self?.ended.append(code) })
        view.copy = { [weak self] in self?.copied.append($0) }
        view.processDelegate = events
        self.events = events
        view.onProcessInput = { [weak self] in self?.answers += $0 }
    }

    /// Havebee se cierra y se vuelve a abrir.
    func reopen(agent: Bool = false, size: NSSize = NSSize(width: 900, height: 600)) throws {
        let screen = view.screen
        view.leaveRunning()
        view.processDelegate = nil
        view.onProcessInput = nil
        view.copy = { _ in }
        known = signals.last?.state ?? known
        (answers, copied, signals) = ([], [], [])
        let session = try #require(bench.sessions.first)
        view = HiveTerminalView(frame: NSRect(origin: .zero, size: size), scrollback: 10_000)
        listen(agent)
        let access = bench.access
        view.returnTo(session, screen: screen, signal: known, keeper: .init(access: access, id: id, note: nil), connect: access.connect)
    }

    var text: String { view.fullText() }
    func shows(_ text: String) async -> Bool { await waitUntil { !self.view.isReturning && self.text.contains(text) } }
}

@MainActor
@Suite("Terminales a cargo del guardián")
struct GuardedTerminalTests {
    @Test("Al volver está todo, con el mismo tamaño, y se le puede escribir")
    func returns() async throws {
        let g = try Guarded("seq 1 300; stty size; read a; echo \"leí $a\"; stty size; read b; exit 4")
        #expect(await g.shows("300"))
        #expect(await g.shows("\(g.view.terminalDimensions.rows) \(g.view.terminalDimensions.cols)"))
        let before = g.text, size = g.view.terminalDimensions
        // La ventana de Havebee todavía no la muestra: el programa no se entera de nada.
        try g.reopen()
        #expect(await waitUntil { !g.view.isReturning })
        #expect(g.text == before && g.view.isProcessRunning && g.view.alphaValue == 1)
        g.view.sendInput(Array("hola\n".utf8)[...])
        #expect(await g.shows("leí hola"))
        #expect(size.rows > 5 && g.ended.isEmpty)
        g.view.sendInput([0x0A])
        #expect(await waitUntil { g.ended == [4] }, "\(g.ended) \(g.bench.sessions)")
        #expect(!g.view.isProcessRunning)
    }

    @Test("Cada parte se rearma con el tamaño que tenía, y después toma el de ahora")
    func resizes() async throws {
        let g = try Guarded("trap 'echo cambió; stty size' WINCH; printf '%0150d\\n' 7; while [ ! -e $D/fin ]; do sleep 0.02; done; echo fin; read x")
        #expect(await g.shows("00007"))
        g.view.setFrameSize(NSSize(width: 1200, height: 500))
        let wide = g.view.terminalDimensions
        #expect(await g.shows("cambió"))
        try g.bench.touch("fin")
        #expect(await g.shows("fin"))
        let before = g.text
        try g.reopen(size: NSSize(width: 1200, height: 500))
        #expect(await waitUntil { !g.view.isReturning })
        #expect(g.text == before && g.view.terminalDimensions == wide)
        // Mostrarla más chica sí le avisa al programa.
        g.view.setFrameSize(NSSize(width: 500, height: 300))
        let small = g.view.terminalDimensions
        g.view.sendInput([0x0A])
        #expect(await waitUntil { !g.ended.isEmpty })
        #expect(small.cols < wide.cols)
    }

    @Test("El tamaño que le dan mientras se rearma vale al terminar")
    func resizedWhileReturning() async throws {
        let g = try Guarded("seq 1 2000; trap 'stty size > $D/size' WINCH; while :; do sleep 0.02; done")
        #expect(await g.shows("2000"))
        try g.reopen(size: NSSize(width: 700, height: 300))
        g.view.setFrameSize(NSSize(width: 1000, height: 400))
        #expect(await waitUntil { !g.view.isReturning })
        #expect(g.view.frame.size == NSSize(width: 1000, height: 400) && g.text.contains("1999\n2000"))
        let expected = "\(g.view.terminalDimensions.rows) \(g.view.terminalDimensions.cols)\n"
        #expect(await waitUntil { (try? String(contentsOf: g.bench.dir.appendingPathComponent("size"), encoding: .utf8)) == expected })
    }

    @Test("Lo de antes de un /clear sigue en el scroll, con su divisoria, las veces que haya sido")
    func keepsClears() async throws {
        let g = try Guarded("echo primera; read a; printf '\\033[2J\\033[3J\\033[H'; echo segunda; read b; printf '\\033[2J'; sleep 0.1; printf '\\033[3J\\033[H'; echo tercera; read c", agent: true)
        #expect(await g.shows("primera"))
        g.view.sendInput([0x0D])
        #expect(await g.shows("segunda"))
        g.view.sendInput([0x0D])
        #expect(await g.shows("tercera"))
        #expect(g.view.screen.clears.count == 2)
        let before = g.text
        #expect(before.contains("primera") && before.contains("segunda"))
        for _ in 0..<2 {
            try g.reopen(agent: true)
            #expect(await waitUntil { !g.view.isReturning })
            #expect(g.text == before, "\(g.text)|||\(before)")
            #expect(g.view.screen.clears.count == 2, "\(g.view.screen)")
        }
    }

    @Test("Un borrado que no pediste (al cambiar el tamaño) borra también al volver")
    func redrawsStillClear() async throws {
        let g = try Guarded("echo viejo; printf '\\033[2J\\033[3J\\033[H'; echo nuevo; read a", agent: true)
        #expect(await g.shows("nuevo"))
        #expect(!g.text.contains("viejo"))
        try g.reopen(agent: true)
        #expect(await g.shows("nuevo"))
        #expect(!g.text.contains("viejo"))
    }

    @Test("Lo que preguntó o copió antes no se repite; lo de ahora sí se contesta")
    func staysQuiet() async throws {
        let g = try Guarded("printf 'uno\\033[6n\\033[c\\007\\033]52;c;aG9sYQ==\\007\\033]7501;state=done\\033\\\\'; echo; while [ ! -e $D/ya ]; do sleep 0.02; done; printf 'dos\\033[6n'; read x")
        #expect(await g.shows("uno"))
        #expect(await waitUntil { !g.answers.isEmpty && g.copied == ["hola"] })
        try g.reopen()
        #expect(await waitUntil { !g.view.isReturning })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(g.answers.isEmpty && g.copied.isEmpty && g.signals.isEmpty)
        try g.bench.touch("ya")
        #expect(await g.shows("dos"))
        #expect(await waitUntil { String(decoding: g.answers, as: UTF8.self).hasSuffix("R") })
    }

    @Test("Si mientras no estaba pasó a pedirte algo, al volver lo dice una vez")
    func tellsTheLastSignal() async throws {
        let g = try Guarded("printf 'uno\\033]7501;state=working\\033\\\\'; while [ ! -e $D/ya ]; do sleep 0.02; done; printf 'dos\\033]7501;state=done\\033\\\\\\033]7501;state=blocked:kind=permission\\033\\\\'; touch $D/listo; read x")
        #expect(await g.shows("uno"))
        #expect(await waitUntil { g.signals.map(\.state) == [.working] })
        g.view.leaveRunning()
        try g.bench.touch("ya")
        #expect(await waitUntil { FileManager.default.fileExists(atPath: g.bench.dir.appendingPathComponent("listo").path) })
        try g.reopen()
        #expect(await g.shows("dos"))
        #expect(g.signals.map(\.state) == [.blocked])
        try g.reopen()
        #expect(await g.shows("dos"))
        #expect(g.signals.isEmpty)
    }

    @Test("La charla de antes entra una sola vez y vuelve con la terminal")
    func restoredHistory() async throws {
        let history = [HistoryEntry(date: .reference, role: .user, text: "pregunta de ayer"), HistoryEntry(date: .reference, role: .assistant, text: "respuesta de ayer")]
        let g = try Guarded("echo arrancó; read x", restoring: history)
        #expect(await g.shows("arrancó"))
        #expect(g.text.components(separatedBy: "pregunta de ayer").count == 2)
        let before = g.text
        try g.reopen(agent: true)
        #expect(await g.shows("arrancó"))
        #expect(g.text == before && g.view.screen.keptLines != nil)
    }

    @Test("De una muy larga vuelve lo último y el programa la dibuja de nuevo")
    func trimmed() async throws {
        let script = #"trap 'printf "\033[?2004\$pdibujo"' WINCH; printf '\033[?2004h'; i=0; while [ $i -lt 9000 ]; do echo "renglón $i"; i=$((i+1)); done; while :; do sleep 0.02; done"#
        let g = try Guarded(script, change: { $0.log = 64 << 10 })
        #expect(await g.shows("renglón 8999"))
        try g.reopen()
        #expect(await g.shows("renglón 8999"))
        #expect(!g.text.contains("renglón 1\n"))
        #expect(await g.shows("dibujo"))
        // Y la terminal quedó como estaba: el modo se prendió en lo que ya no está.
        #expect(await waitUntil { String(decoding: g.answers, as: UTF8.self).contains("\u{1B}[?2004;1$y") })
    }

    @Test("Si terminó mientras no estaba, muestra lo último y avisa cómo")
    func endedMeanwhile() async throws {
        let g = try Guarded("echo empezó; while [ ! -e $D/fin ]; do sleep 0.02; done; echo listo; exit 6")
        #expect(await g.shows("empezó"))
        g.view.leaveRunning()
        try g.bench.touch("fin")
        #expect(await waitUntil { g.bench.running.isEmpty })
        try g.reopen()
        #expect(await waitUntil { g.ended == [6] })
        #expect(g.text.contains("empezó\nlisto") && !g.view.isReturning && g.view.alphaValue == 1)
        #expect(await waitUntil { g.bench.sessions.isEmpty })
    }

    @Test("Soltar la terminal la cierra, como una de Havebee")
    func released() async throws {
        let g = try Guarded("trap '' TERM HUP; echo listo; while :; do sleep 0.05; done")
        #expect(await g.shows("listo"))
        #expect(g.bench.running.count == 1)
        try autoreleasepool { try g.release() }
        #expect(await waitUntil { g.bench.running.isEmpty })
    }

    @Test("Pegar mucho llega entero y en orden, aunque el programa tarde en leer")
    func largePaste() async throws {
        let g = try Guarded("stty raw -echo; echo listo; sleep 0.3; head -c 600000 | cksum; read x")
        #expect(await g.shows("listo"))
        var bytes: [UInt8] = []
        for n in 0..<100_000 { bytes += Array(String(format: "%05d\n", n).utf8) }
        for start in stride(from: 0, to: bytes.count, by: 1000) { g.view.sendInput(bytes[start..<min(start + 1000, bytes.count)]) }
        let sum = Process(), input = Pipe(), output = Pipe()
        sum.executableURL = URL(fileURLWithPath: "/usr/bin/cksum")
        sum.standardInput = input
        sum.standardOutput = output
        try sum.run()
        DispatchQueue.global().async { [bytes] in
            input.fileHandleForWriting.write(Data(bytes))
            try? input.fileHandleForWriting.close()
        }
        let expected = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(await g.shows(expected), "\(expected)")
    }

    @Test("Si el guardián no abre, sigue como siempre y lo que escribiste no se pierde")
    func fallsBack() async throws {
        _ = NSApplication.shared
        let view = HiveTerminalView(frame: NSRect(x: 0, y: 0, width: 700, height: 300), scrollback: 1_000)
        let nobody = GuardianAccess(trust: GuardianTrust(requirement: nil), connect: { throw POSIXError(.ENOENT) }, running: { [] })
        view.keeper = .init(access: nobody, id: UUID(), note: nil)
        view.startProcess(executable: "/bin/sh", args: ["-c", "read a; echo \"leí $a\"; read b"], environment: ["PATH=/usr/bin:/bin"], currentDirectory: "/")
        view.sendInput(Array("rápido\n".utf8)[...])
        #expect(await waitUntil { view.fullText().contains("leí rápido") })
        #expect(!view.outlivesHavebee && view.isProcessRunning)
        view.hangUp(grace: 0.2)
        #expect(await waitUntil { !view.isProcessRunning })
    }
}

private extension Guarded {
    func release() throws { view = HiveTerminalView(frame: .zero) }
}
