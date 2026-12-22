import AppKit
import HiveCore

/// Escribe en una sesión lo que le respondiste desde un aviso o desde el Inicio, como si lo hubieras tipeado.
@MainActor
enum ReplySender {
    /// Cómo terminó el envío.
    enum Outcome: Equatable {
        /// Se escribió en la terminal y se mandó con Enter.
        case typed
        /// La sesión no estaba corriendo: se abrió y el texto quedó en el portapapeles.
        case copied
        /// La sesión está pidiendo permiso: escribir ahí (y mandar Enter) podría aprobar el pedido
        /// sin querer. Se abrió y el texto quedó en el portapapeles.
        case heldForPermission
        /// Está en pausa por el límite de uso: puede tener abierto el menú de Claude, y el Enter elegiría
        /// algo ahí. Se abrió y el texto quedó en el portapapeles.
        case heldForLimit
        /// Dejaste algo sin mandar en la terminal: la respuesta se le pegaría y saldría todo junto. Se abrió y
        /// el texto quedó en el portapapeles.
        case heldForDraft
        /// La sesión ya no existe.
        case missing
    }

    /// Por qué ahora no se le puede escribir a una sesión.
    enum Obstacle: Equatable {
        case missing
        /// No está corriendo.
        case closed
        /// Está pidiendo permiso: el Enter elegiría la opción marcada (casi siempre «Sí»).
        case permission
        /// En pausa por el límite de uso: el Enter elegiría en el menú de Claude.
        case limit
        /// Recién se abrió: todavía no lee lo que se le pega, o puede estar preguntando algo.
        case starting
        /// Hace rato que se abrió y no avisó nada: puede seguir preguntando algo, o es uno que no avisa.
        case silent
    }

    /// Cuánto se le da a un agente para avisar que arrancó.
    static let startupTime: TimeInterval = 15

    static func obstacle(to sessionId: UUID, store: AppStore) -> Obstacle? {
        guard store.sessionContext(sessionId) != nil else { return .missing }
        guard let rt = store.runtimes[sessionId], rt.isRunning, !rt.status.isStopping, rt.terminal != nil else { return .closed }
        return switch rt.status {
        case .attention: .permission
        case .paused: .limit
        default: nil
        }
    }

    /// Cómo terminó `deliver`.
    enum Delivery: Equatable {
        case sent
        /// No se escribió nada.
        case blocked(Obstacle)
        /// Quedó escrito en la sesión, pero sin el Enter: en el medio pidió permiso, se pausó o se cerró.
        case unsubmitted(Obstacle)
    }

    static let pasteStart: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E] // ESC [200~
    static let pasteEnd: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E] // ESC [201~

    /// El texto a escribir. Si el programa activó el pegado entre corchetes, va así: un texto con
    /// saltos de línea llega entero en lugar de mandarse de a una línea.
    /// Sin caracteres de control (salvo saltos de línea y tabulaciones): un ESC en el texto podría
    /// cerrar el pegado antes de tiempo y lo que sigue llegaría como teclas, y un Ctrl-C o un
    /// retorno de carro cortarían o mandarían la respuesta a la mitad. Sin pegado entre corchetes,
    /// un salto de línea también la mandaría a la mitad, así que pasa a ser un espacio.
    static func payload(_ text: String, bracketed: Bool) -> [UInt8] {
        var clean = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                clean.append(bracketed ? scalar : " ")
            } else if scalar == "\t" || scalar.properties.generalCategory != .control {
                clean.append(scalar)
            }
        }
        let bytes = Array(String(clean).utf8)
        return bracketed ? pasteStart + bytes + pasteEnd : bytes
    }

    /// Manda `text` a la sesión. El Enter va un instante después (como al tipear), por la
    /// misma entrada que el teclado: así el store la pasa a «Trabajando» por el camino normal.
    @discardableResult
    static func send(_ text: String, sessionId: UUID, store: AppStore, pasteboard: NSPasteboard = .general,
                     submitDelay: TimeInterval = 0.03,
                     activateApp: (() -> Void)? = nil) -> Outcome {
        switch obstacle(to: sessionId, store: store) {
        case .missing: return .missing
        case .permission:
            // Un aviso viejo de «Tu turno» puede llegar cuando la sesión ya pide permiso. Mejor que lo veas vos.
            handOver(text, sessionId: sessionId, store: store, pasteboard: pasteboard, activateApp: activateApp,
                     alert: AppAlert(title: String(localized: "La sesión está pidiendo permiso"),
                                     message: String(localized: "No escribí tu respuesta para no contestar el pedido sin querer. Fijate qué pide; tu respuesta quedó en el portapapeles.")))
            return .heldForPermission
        case .limit:
            handOver(text, sessionId: sessionId, store: store, pasteboard: pasteboard, activateApp: activateApp,
                     alert: AppAlert(title: String(localized: "Claude está en pausa por el límite de uso"),
                                     message: String(localized: "No escribí tu respuesta: Claude puede estar preguntando qué hacer hasta que se libere. Quedó en el portapapeles.")))
            return .heldForLimit
        case nil:
            guard let rt = store.runtimes[sessionId], let terminal = rt.terminal else { return .missing }
            if rt.draft.hasAnyLetter {
                handOver(text, sessionId: sessionId, store: store, pasteboard: pasteboard, activateApp: activateApp,
                         alert: AppAlert(title: String(localized: "La sesión tiene algo a medio escribir en la terminal"),
                                         message: String(localized: "No escribí tu respuesta para no mandarla pegada a eso. Quedó en el portapapeles.")))
                return .heldForDraft
            }
            let bracketed = terminal.terminalStateSnapshot().bracketedPasteMode
            terminal.sendInput(payload(text, bracketed: bracketed)[...])
            DispatchQueue.main.asyncAfter(deadline: .now() + submitDelay) { [weak terminal, weak rt] in
                // Si justo ahí pidió permiso o entró en pausa, el Enter elegiría por vos: el texto queda escrito.
                guard let rt, rt.status != .attention, rt.status != .paused else { return }
                terminal?.sendInput([13])
            }
            return .typed
        case .closed, .starting, .silent:
            // Sin proceso no hay a quién escribirle: abrimos la sesión y dejamos el texto a mano.
            handOver(text, sessionId: sessionId, store: store, pasteboard: pasteboard, activateApp: activateApp,
                     alert: AppAlert(title: String(localized: "Copié tu respuesta"), message: String(localized: "Pegala cuando arranque la sesión.")))
            return .copied
        }
    }

    /// Manda un texto de varias líneas como un solo pedido, sin abrir la sesión ni tocar el portapapeles.
    /// Si no puede ir entero, no escribe nada: sin pegado entre corchetes se perderían los saltos de línea.
    /// El Enter espera más que en `send`, para que un agente termine de recibir un pegado largo.
    /// Mientras el agente no avisó nada, ese Enter podría contestar lo que pregunta al arrancar: no se manda,
    /// salvo que ya haya pasado un rato y lo pidas igual (`evenIfSilent`).
    static func deliver(_ text: String, to sessionId: UUID, store: AppStore, submitDelay: Duration = .milliseconds(400),
                        evenIfSilent: Bool = false) async -> Delivery {
        if let obstacle = obstacle(to: sessionId, store: store) { return .blocked(obstacle) }
        guard let rt = store.runtimes[sessionId], let terminal = rt.terminal, terminal.terminalStateSnapshot().bracketedPasteMode else {
            return .blocked(.starting)
        }
        if !rt.hasSpoken, !evenIfSilent {
            let launched = store.sessionContext(sessionId)?.session.lastLaunchedAt ?? .distantPast
            return .blocked((0..<startupTime).contains(store.environment.now().timeIntervalSince(launched)) ? .starting : .silent)
        }
        terminal.sendInput(payload(text, bracketed: true)[...])
        try? await Task.sleep(for: submitDelay)
        if let obstacle = obstacle(to: sessionId, store: store) { return .unsubmitted(obstacle) }
        guard store.runtimes[sessionId]?.terminal === terminal else { return .unsubmitted(.closed) }
        terminal.sendInput([13])
        return .sent
    }

    /// Abre la sesión, trae Hive al frente y deja el texto en el portapapeles con un aviso.
    private static func handOver(_ text: String, sessionId: UUID, store: AppStore, pasteboard: NSPasteboard,
                                 activateApp: (() -> Void)?, alert: AppAlert) {
        HiveNavigator.reveal(store, session: sessionId)
        if let activateApp { activateApp() } else { NSApp?.activate(ignoringOtherApps: true) }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        store.alert = alert
    }
}
