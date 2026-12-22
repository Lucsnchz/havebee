import Foundation
import HiveCore
import SwiftTerm

/// El programa de una terminal: uno de Havebee, o uno del guardián, que sigue cuando ella se cierra.
@MainActor
protocol TerminalProcess: AnyObject {
    var isRunning: Bool { get }
    /// 0 si no hay.
    var pid: pid_t { get }
    /// La terminal abierta, para saber qué corre en primer plano. -1 si no hay.
    var descriptor: Int32 { get }
    func send(_ data: ArraySlice<UInt8>)
    func resize(_ size: winsize)
    /// Le pide que termine.
    func terminate()
    /// Lo corta aunque ignore el pedido (ver `HiveTerminalView.hangUp`).
    func hangUp(grace: TimeInterval, letsItSave: Bool)
}

/// Uno que se corta al cerrar Havebee.
@MainActor
final class OwnProcess: TerminalProcess {
    private let process: LocalProcess

    init(delegate: LocalProcessDelegate) { process = LocalProcess(delegate: delegate, dispatchQueue: .main) }

    var isRunning: Bool { process.running }
    var pid: pid_t { process.shellPid }
    var descriptor: Int32 { process.childfd }

    func start(executable: String, args: [String], environment: [String], directory: String) {
        process.startProcess(executable: executable, args: args, environment: environment, currentDirectory: directory)
    }

    func send(_ data: ArraySlice<UInt8>) { process.send(data: data) }

    func resize(_ size: winsize) {
        var size = size
        _ = process.updateWindowSize(&size)
    }

    func terminate() { process.terminate() }

    func hangUp(grace: TimeInterval, letsItSave: Bool) {
        guard isRunning else { return }
        let child = ProcessIdentity(pid: pid)
        terminate()
        guard let child else { return }
        if letsItSave {
            escalate(child, signals: [SIGKILL], every: grace)
        } else {
            escalate(child, signals: [SIGHUP, SIGKILL], every: grace / 2)
        }
    }

    private func escalate(_ child: ProcessIdentity, signals: [Int32], every delay: TimeInterval) {
        guard let signal = signals.first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                // Si ya terminó (o la terminal arrancó otro proceso), no se toca nada.
                guard let self, self.isRunning, self.pid == child.pid else { return }
                child.send(signal, group: signal == SIGKILL)
                self.escalate(child, signals: Array(signals.dropFirst()), every: delay)
            }
        }
    }
}

/// Uno del guardián. Lo que escribís le llega derecho, porque el guardián presta la terminal ya abierta.
@MainActor
final class GuardedProcess: TerminalProcess {
    enum Event {
        /// Volvió: lo que sigue es lo que ya había salido, desde ese byte.
        case returning(from: Int)
        /// Cómo estaba la terminal ahí, si falta el principio.
        case prologue([UInt8])
        case output([UInt8])
        case resized(TerminalSize)
        case live
        case ended(Int32?)
        /// No se pudo abrir. Con lo que se escribió mientras tanto, para no perderlo.
        case unavailable(POSIXErrorCode, typed: [UInt8])
    }

    private(set) var isRunning = true
    private(set) var pid: pid_t = 0
    private(set) var descriptor: Int32 = -1
    private let returns: Bool
    private let onEvent: (Event) -> Void
    private var connection: GuardianConnection!
    private var writer: TerminalWriter?
    private var typed: [UInt8] = []
    /// Ya se le pidió que termine.
    private var isEnding = false
    private var identity: ProcessIdentity?
    /// Lo que llegó mientras la pantalla terminaba de asimilar lo anterior.
    private var held: [GuardianConnection.Event]?
    /// Se va Havebee, no el programa.
    private nonisolated(unsafe) var isLeft = false

    /// `returns`: si vuelve a una que ya estaba abierta.
    init(_ request: GuardianRequest, prologue: [UInt8] = [], trust: GuardianTrust, connect: @escaping @Sendable () throws -> Int32,
         onEvent: @escaping (Event) -> Void) {
        returns = request.action == .attach
        self.onEvent = onEvent
        connection = GuardianConnection(trust: trust) { [weak self] event in
            guard let self else {
                if case .opened(_, let terminal?) = event { close(terminal) }
                return
            }
            receive(event)
        }
        connection.open(request, prologue: prologue, connect: connect)
    }

    deinit {
        // Soltar la terminal no la cierra, como pasa con una propia: hay que pedirlo.
        if !isLeft { connection.finish(GuardianFinish(grace: 2, forgets: true)) }
        connection.close()
        writer?.close()
    }

    func send(_ data: ArraySlice<UInt8>) {
        if let writer { writer.write(Data(data)) } else if isRunning { typed += data }
    }

    func resize(_ size: winsize) { connection.resize(TerminalSize(columns: size.ws_col, rows: size.ws_row)) }

    func terminate() {
        isEnding = true
        if let identity { identity.send(SIGTERM) } else { connection.finish(GuardianFinish(grace: 1)) }
    }

    func hangUp(grace: TimeInterval, letsItSave: Bool) {
        isEnding = true
        connection.finish(GuardianFinish(grace: grace, letsItSave: letsItSave))
    }

    func note(_ note: Data) { connection.note(note) }

    /// Havebee se cierra: el programa sigue.
    func leave() {
        isLeft = true
        connection.flush()
        connection.close()
    }

    /// Havebee se cierra y el programa también: el guardián termina de cerrarlo.
    func finishAndLeave(grace: TimeInterval, letsItSave: Bool) {
        isEnding = true
        connection.finish(GuardianFinish(grace: grace, letsItSave: letsItSave, forgets: true))
        leave()
    }

    private func receive(_ event: GuardianConnection.Event) {
        guard held == nil else {
            held?.append(event)
            return
        }
        switch event {
        case .opened(let session, let terminal):
            pid = session.pid
            identity = ProcessIdentity(pid: session.pid)
            if let terminal {
                descriptor = terminal
                writer = TerminalWriter(terminal)
                if !typed.isEmpty { writer?.write(Data(typed)) }
            }
            typed = []
            if returns { onEvent(.returning(from: session.start ?? 0)) }
        case .prologue(let bytes):
            onEvent(.prologue(bytes))
        case .output(let bytes):
            onEvent(.output(bytes))
        case .resized(let size):
            if returns { onEvent(.resized(size)) }
        case .live:
            guard returns else { return }
            // SwiftTerm cuenta después, por la cola principal, lo que encontró en lo que acaba de dibujar (la campana,
            // lo que el programa copió). Eso también es viejo: se espera a que lo diga.
            held = []
            DispatchQueue.main.async { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.settle() } }
            }
        case .ended(let ending):
            connection.forget()
            over()
            onEvent(.ended(ending.code))
        case .lost(let error):
            let wasOpen = pid != 0
            let typed = typed
            over()
            onEvent(wasOpen || returns || isEnding ? .ended(nil) : .unavailable(error, typed: typed))
        }
    }

    private func settle() {
        onEvent(.live)
        let waiting = held ?? []
        held = nil
        waiting.forEach(receive)
    }

    private func over() {
        isRunning = false
        // Ya no hay nada que cerrar.
        isLeft = true
        identity = nil
        writer?.close()
        writer = nil
        descriptor = -1
        typed = []
    }
}

/// Le escribe a una terminal sin frenar a Havebee, aunque el programa no lea.
final class TerminalWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "havebee.terminal.writing", qos: .userInteractive)
    private let fd: Int32
    private let lock = NSLock()
    private var isClosed = false

    /// `fd` pasa a ser suyo.
    init(_ fd: Int32) {
        self.fd = fd
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    func write(_ data: Data) {
        queue.async { [self] in
            var rest = data[...]
            while !rest.isEmpty, !(lock.withLock { isClosed }) {
                let count = rest.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
                if count > 0 {
                    rest = rest.dropFirst(count)
                } else if count < 0, errno == EAGAIN {
                    var ready = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    // De a poco, para notar si la cierran mientras tanto.
                    if poll(&ready, 1, 200) > 0, ready.revents & Int16(POLLOUT) == 0 { return }
                } else if !(count < 0 && errno == EINTR) {
                    return
                }
            }
        }
    }

    func close() {
        lock.withLock { isClosed = true }
        queue.async { [fd] in Darwin.close(fd) }
    }
}
