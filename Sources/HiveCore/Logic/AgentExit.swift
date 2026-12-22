import Foundation

/// Cuándo un agente se cerró solo (un error interno, falta de memoria, alguien lo mató) y qué se dice.
public enum AgentExit {
    /// Solo si estaba en algo o te esperaba, y no terminó bien ni se lo pediste vos. `code` es nil si lo
    /// cortó una señal. `unseen`: una que se lanzó de fondo también te espera, aunque no hayas hablado.
    public static func closedByItself(status: SessionStatus, code: Int32?, requested: Bool, unseen: Bool = false) -> Bool {
        guard code != 0, !requested else { return false }
        return status == .working || status == .paused || status.needsYou || (status == .idle && unseen)
    }

    /// «Claude dejó de correr a mitad de la tarea (código 1): reabrila para seguir.»
    public static func text(agent: SessionKind, status: SessionStatus, code: Int32?) -> String {
        let name = agent.defaultName
        return switch (status == .working || status == .paused, code) {
        case (true, let code?): String(localized: "\(name) dejó de correr a mitad de la tarea (código \(code)): reabrila para seguir.")
        case (true, nil): String(localized: "\(name) dejó de correr a mitad de la tarea: reabrila para seguir.")
        case (false, let code?): String(localized: "\(name) dejó de correr (código \(code)): reabrila para seguir.")
        case (false, nil): String(localized: "\(name) dejó de correr: reabrila para seguir.")
        }
    }
}

/// Si lo último que escribiste en un agente era para cerrarlo: Ctrl+C, Ctrl+D o un comando como /exit.
/// Algunos salen entonces con un código que no es 0, y no quiere decir que se hayan cerrado solos.
public struct AgentCloseRequest: Sendable {
    /// Lo que puede tardar en cerrarse después del pedido: guarda la charla y corre sus hooks.
    static let window: TimeInterval = 10
    private static let commands: Set<String> = ["/exit", "/quit", "exit", "quit", ":q", ":q!", ":wq", ":wq!"]

    private var line = ""
    private var requestedAt: Date?

    public init() {}

    /// Cada cosa que mandás a la terminal, tal como sale del teclado.
    public mutating func typed(_ bytes: ArraySlice<UInt8>, at now: Date) {
        if TerminalInput.isControl("c", bytes) || TerminalInput.isControl("d", bytes) {
            line = ""
            requestedAt = now
            return
        }
        let submits = TerminalInput.isSubmit(bytes)
        // Una flecha u otra tecla especial no agrega texto.
        if bytes.first != 0x1B {
            for scalar in String(decoding: bytes, as: UTF8.self).unicodeScalars {
                if scalar.value == 0x7F { _ = line.popLast() } else if scalar.value >= 0x20 { line.unicodeScalars.append(scalar) }
            }
        }
        guard submits else { return }
        requestedAt = Self.closes(line) ? now : nil
        line = ""
    }

    /// Si un cierre a esta hora es la respuesta a lo que escribiste.
    public func explainsExit(at now: Date) -> Bool {
        guard let requestedAt else { return false }
        return now.timeIntervalSince(requestedAt) <= Self.window
    }

    /// «/ex» y Enter también sale: el agente completa el comando.
    static func closes(_ line: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces).lowercased()
        return commands.contains(line) || (line.count > 2 && ["/exit", "/quit"].contains { $0.hasPrefix(line) })
    }
}
