import AppKit
import HiveCore
import os
import SwiftTerm

/// Lo que hace falta para rearmar una pantalla y no está en lo que escribió el programa.
struct TerminalScreen: Codable, Equatable {
    /// Las veces que limpiaste con /clear y Havebee guardó lo anterior en el scroll.
    struct Clear: Codable, Equatable {
        /// Desde qué byte de la salida.
        var offset: Int
        var date: Date
    }

    /// Cuántas líneas entran, si tiene la charla de antes.
    var keptLines: Int?
    var clears: [Clear] = []
}

/// Avisos de la terminal hacia quien la usa (sesión o comando).
@MainActor
protocol HiveTerminalDelegate: AnyObject {
    func terminalTitleChanged(_ terminal: HiveTerminalView, title: String)
    func terminalProgramSignaled(_ terminal: HiveTerminalView, signal: AgentSignal)
    func terminalProcessTerminated(_ terminal: HiveTerminalView, exitCode: Int32?)
}

/// Terminal de Hive: una vista de SwiftTerm con su propio proceso. Manejamos el proceso nosotros
/// (en lugar de `LocalProcessTerminalView`) para ver cada byte antes de dibujarlo y poder
/// conservar lo anterior cuando un agente limpia la pantalla con /clear.
public final class HiveTerminalView: TerminalView, TerminalViewDelegate, LocalProcessDelegate {
    private var process: TerminalProcess!
    weak var processDelegate: HiveTerminalDelegate?
    /// Lo que escribe el usuario (teclado, pegar, soltar). No incluye las respuestas automáticas.
    /// Lo pegado avisa un instante después de mandarlo (ver `deliverFromTerminal`).
    var onUserInput: ((ArraySlice<UInt8>) -> Void)?
    /// Todo lo que le llega al proceso, también las respuestas automáticas (para las pruebas).
    var onProcessInput: ((ArraySlice<UInt8>) -> Void)?
    private var onOutput: (() -> Void)?
    /// Arrastraste para seleccionar, pero el programa usa el mouse y se quedó con el arrastre.
    var onCapturedDrag: (() -> Void)?
    /// Dónde apretaste, si el programa se quedó con el clic.
    private var capturedPress: NSPoint?
    /// Solo Codex: cola acotada del proceso para recuperar su diagnóstico y borrador de arranque.
    /// `feed`/`restoreHistory` no entran acá: una cita del error en el historial no es un fallo nuevo.
    /// Al apagarlo (Codex ya arrancó) se suelta lo guardado.
    var capturesStartupOutput = false {
        didSet { if !capturesStartupOutput { startupOutput.clear() } }
    }
    private var startupOutput = OutputTail(limit: 256 * 1024)

    func codexStartupFailure() -> CodexStartupFailure? {
        CodexStartupFailure.parse(output: startupOutput.text)
    }

    /// Si un agente borra pantalla y scroll justo después de un Enter (como /clear), en vez de
    /// perder todo dejamos la pantalla en el scroll con una línea divisoria. Lo activa el store
    /// en las sesiones de agente, así que también dice si la terminal es de un agente.
    var preservesScrollbackOnClear = false
    /// La terminal muestra la salida de un comando (`zsh -c`): no hay prompt que redibujar, así que
    /// «Limpiar» borra solo lo que se ve y no le manda Ctrl+L al programa (llegaría a su entrada).
    var isCommandOutput = false
    private var preserver = ClearPreserver()
    /// Adónde va lo que copia un programa (las pruebas no tocan tu portapapeles).
    var copy: (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    /// Reloj inyectable para las pruebas.
    var now: () -> Date = Date.init

    /// Carpeta donde arrancó el proceso, y la que avisó el shell después con OSC 7.
    private(set) var startDirectory: String?
    private(set) var reportedDirectory: String?
    /// Contra qué carpeta se resuelven los enlaces relativos. Si el shell no avisa (zsh sin configurar solo
    /// lo hace en Terminal.app), se le pregunta a macOS en cuál está; terminado el proceso, donde arrancó.
    var workingDirectory: String? { reportedDirectory ?? processDirectory ?? startDirectory }
    private var processDirectory: String? { process.isRunning ? ProcessDirectory.current(of: process.pid) : nil }
    /// Qué hacer con un enlace resuelto (⌘clic o «Abrir enlace»). Por defecto, abrirlo.
    var openLinkTarget: ((TerminalLink.Target) -> Void)?

    /// De dónde lee sus ajustes y cuáles aplicó la última vez (los pone `TerminalTheme.apply`).
    private(set) var preferencesDefaults: UserDefaults = .standard
    private(set) var appliedPreferences: TerminalPreferences?
    private var appliedLightPalette: Bool?
    private var defaultsObserver: TerminalDefaultsObserver?

    /// Mientras arrastran algo encima, el borde se pinta con el color del cursor.
    var isDropTarget = false {
        didSet { updateDropHighlight() }
    }
    var dropHighlightLayer: CALayer?
    private var isPastingAsUser = false
    /// Lo que Codex preguntó al arrancar y todavía no contestaste.
    private var startupQuestion: AgentSignal?
    /// Una tecla o la rueda está moviendo el scroll (ver `TerminalScrollBar.scrolled`).
    private var isScrollingByHand = false
    /// Si estás leyendo más arriba y qué llegó mientras tanto (ver `TerminalEndButton`).
    let reading = TerminalReading()
    /// Con el scroll en otro lado que el final. La pantalla alternativa no tiene scroll.
    var isScrolledUp: Bool { canScroll && scrollPosition < 1 }

    /// Cómo se llama en SwiftTerm la vista que dibuja su barra de desplazamiento.
    static let builtInScrollIndicator = NSUserInterfaceItemIdentifier("SwiftTermOverlayScrollerIndicator")

    /// `scrollback`: cuántas líneas se guardan para volver con el scroll (SwiftTerm trae 500).
    init(frame: NSRect, scrollback: Int) {
        super.init(frame: frame, font: nil, options: TerminalOptions(scrollback: scrollback))
        terminalDelegate = self
        process = OwnProcess(delegate: self)
        // La campana destella; si la terminal no se ve, además pide atención (sin sonido).
        bellStyle = .soundAndVisual
        registerForDraggedTypes(TerminalDrop.types)
        // La barra de desplazamiento es la de Hive (ver `TerminalScrollBar`): con las dos se verían dobles.
        subviews.first { $0.identifier == Self.builtInScrollIndicator }?.removeFromSuperview()
        TerminalKeyMonitor.install()
        TerminalWheelMonitor.install()
    }

    override convenience init(frame: NSRect) {
        self.init(frame: frame, scrollback: 10_000)
    }

    required init?(coder: NSCoder) { fatalError("No se usa desde storyboards") }

    func startProcess(executable: String, args: [String], environment: [String], currentDirectory: String) {
        startDirectory = currentDirectory
        reportedDirectory = nil
        guard let keeper else {
            startOwnProcess(executable: executable, args: args, environment: environment, currentDirectory: currentDirectory)
            return
        }
        let size = getWindowSize()
        let request = GuardianRequest(.start, id: keeper.id, program: .init(executable: executable, arguments: args, environment: environment, directory: currentDirectory),
                                      size: TerminalSize(columns: size.ws_col, rows: size.ws_row), note: keeper.note)
        let prologue = restored
        restored = []
        outputOffset = prologue.count
        process = GuardedProcess(request, prologue: prologue, trust: keeper.access.trust, connect: keeper.access.connect) { [weak self] event in
            guard let self else { return }
            guard case .unavailable(let error, let typed) = event else { return receive(event) }
            // Sin guardián, como siempre: se corta al cerrar Havebee.
            Self.log.error("El guardián no pudo abrir la terminal: \(error.rawValue)")
            self.keeper = nil
            startOwnProcess(executable: executable, args: args, environment: environment, currentDirectory: currentDirectory)
            if !typed.isEmpty { process.send(typed[...]) }
        }
    }

    private static let log = Logger(subsystem: "com.lucianosanchez.hive", category: "guardian")

    private func startOwnProcess(executable: String, args: [String], environment: [String], currentDirectory: String) {
        let own = OwnProcess(delegate: self)
        process = own
        own.start(executable: executable, args: args, environment: environment, directory: currentDirectory)
    }

    func terminate() { process.terminate() }

    /// Corta el proceso aunque ignore SIGTERM, como un shell interactivo (`zsh -i`, el de las sesiones
    /// de Terminal y el de los comandos compuestos). Primero SIGTERM; si a la mitad de `grace` sigue
    /// vivo, SIGHUP (como al cerrar una ventana de Terminal: zsh se lo pasa a sus trabajos), y si al
    /// terminar el plazo todavía sigue, SIGKILL a todo su grupo: lo que lanzó tampoco queda vivo.
    /// `letsItSave`: sin el SIGHUP del medio, que corta a un agente que todavía está guardando la
    /// conversación si no lo maneja; el plazo entero es suyo.
    func hangUp(grace: TimeInterval = 1, letsItSave: Bool = false) {
        guard process.isRunning else { return }
        process.hangUp(grace: grace, letsItSave: letsItSave)
    }

    /// Lo usan el menú de la sesión, el dock y los paneles.
    var isProcessRunning: Bool { process.isRunning }

    /// El trabajo en primer plano, si no es el mismo proceso que lanzó la terminal (en una sesión de
    /// Terminal, el shell esperando en el prompt): un `npm run dev`, un build. Devuelve su nombre (""
    /// si no se pudo leer), o nil si no hay ninguno. Es lo que mira Terminal.app para preguntar antes
    /// de cerrar una ventana: el grupo de procesos que tiene la terminal en primer plano.
    var foregroundJob: String? {
        guard let group = foregroundGroup else { return nil }
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(group, &name, UInt32(name.count)) > 0 else { return "" }
        return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private var foregroundGroup: pid_t? {
        guard process.isRunning else { return nil }
        let fd = process.descriptor
        let leader = process.pid
        guard fd >= 0, leader > 0 else { return nil }
        let group = tcgetpgrp(fd)
        guard group > 0, group != leader else { return nil }
        return group
    }

    /// Lo mismo, con la línea para mostrar en la pestaña. De otro usuario (`sudo`) solo se sabe el nombre.
    var foregroundCommand: ForegroundCommand? {
        guard let group = foregroundGroup else { return nil }
        let shell = process.pid
        let arguments = ProcessArguments.read(group) ?? foregroundJob.map { [$0] } ?? []
        // Con los argumentos del propio shell es una copia suya: un `( … )`, o todavía no lanzó el programa.
        let label = arguments == ProcessArguments.read(shell) ? nil : CommandLabel.text(arguments)
        var children = [pid_t](repeating: 0, count: 64)
        _ = proc_listchildpids(shell, &children, Int32(children.count * MemoryLayout<pid_t>.size))
        return ForegroundCommand(group: group, label: label, isPipeline: children.filter { $0 > 0 && getpgid($0) == group }.count > 1)
    }

    /// Si alguna vez se le pidió lanzar un proceso. Una sesión de agente que terminó sin haberlo
    /// lanzado es la que no encontró el programa en el PATH.
    var hasStartedProcess: Bool { startDirectory != nil }

    func setProcessOutputHandler(_ handler: @escaping () -> Void) { onOutput = handler }

    /// Recupera la charla de otros procesos dentro del mismo scroll antes de arrancar la IA.
    /// Se deja una pantalla vacía para que el TUI pueda posicionar el cursor sin pisar el historial.
    func restoreHistory(_ entries: [HistoryEntry], agent: SessionKind) {
        guard !entries.isEmpty else { return }
        let dimensions = terminalDimensions
        let rendered = ConversationTerminalRenderer.render(entries, agent: agent, columns: dimensions.cols)
        guard !rendered.ansi.isEmpty else { return }
        keepScrollback(lines: rendered.lineCount + 10_000)
        let text = rendered.ansi.replacingOccurrences(of: "\n", with: "\r\n")
            + String(repeating: "\r\n", count: max(dimensions.rows, 1)) + "\u{1B}[H"
        if keeper != nil { restored += Array(text.utf8) }
        feed(text: text)
    }

    /// El scroll es de toda la conversación: entra entera y el programa no la borra.
    private func keepScrollback(lines: Int) {
        keptLines = lines
        changeScrollback(lines)
        preserver.protectsScrollback = true
        preservesScrollbackOnClear = true
    }

    // MARK: - El guardián

    /// Con esto, la terminal es del guardián: sigue cuando Havebee se cierra.
    struct Keeper {
        let access: GuardianAccess
        let id: UUID
        /// Lo que Havebee necesita saber al volver. Va cambiando (ver `note`).
        var note: Data?
    }

    var keeper: Keeper?
    /// Lo que había antes de arrancar el programa: al volver, va primero.
    private var restored: [UInt8] = []
    /// Cuánto escribió el programa hasta ahora, con `restored`.
    private var outputOffset = 0
    private var keptLines: Int?
    private var clears: [TerminalScreen.Clear] = []
    private var returning: Returning?

    /// Sigue cuando Havebee se cierra.
    var outlivesHavebee: Bool { process is GuardedProcess && process.isRunning }

    /// Lo que no sale de lo que escribió el programa.
    var screen: TerminalScreen { TerminalScreen(keptLines: keptLines, clears: clears) }

    func note(_ note: Data) {
        guard keeper != nil, keeper?.note != note else { return }
        keeper?.note = note
        (process as? GuardedProcess)?.note(note)
    }

    /// Havebee se cierra y el programa sigue.
    func leaveRunning() { (process as? GuardedProcess)?.leave() }

    /// Havebee se cierra y esto también. A uno del guardián, él lo termina de cerrar.
    func finishForQuit(grace: TimeInterval, letsItSave: Bool) {
        if let guarded = process as? GuardedProcess {
            guarded.finishAndLeave(grace: grace, letsItSave: letsItSave)
        } else {
            process.terminate()
        }
    }

    /// Rearma la pantalla de un programa que siguió mientras Havebee no estaba. `signal`: lo último que se le escuchó
    /// decir de su turno. Si al terminar dice otra cosa, se avisa.
    func returnTo(_ session: GuardianSession, screen: TerminalScreen, signal: AgentSignal.State? = nil, keeper: Keeper,
                  connect: @escaping @Sendable () throws -> Int32) {
        startDirectory = session.directory
        reportedDirectory = nil
        self.keeper = keeper
        if let lines = screen.keptLines { keepScrollback(lines: lines) }
        returning = Returning(clears: screen.clears, signal: signal, grid: measureGrid())
        alphaValue = 0
        process = GuardedProcess(GuardianRequest(.attach, id: session.id), trust: keeper.access.trust, connect: connect) { [weak self] in self?.receive($0) }
    }

    /// La pantalla se está rearmando con lo que ya había pasado: no se contesta, no suena y no se copia nada.
    var isReturning: Bool { returning != nil }

    private struct Returning {
        var clears: [TerminalScreen.Clear]
        let signal: AgentSignal.State?
        /// La hora del último, que es la que dice su divisoria.
        var date: Date?
        let grid: Grid
        var wasTrimmed = false
        /// El tamaño que le dieron mientras tanto.
        var wanted: NSSize?
        var isSizing = false
    }

    /// Cuánto mide cada letra, y lo que se lleva la barra de desplazamiento del sistema.
    private struct Grid {
        let cell: NSSize
        let margin: CGFloat

        func frame(for size: TerminalSize) -> NSSize {
            // Media letra de más: el redondeo no puede dejar una columna menos.
            NSSize(width: cell.width * (CGFloat(size.columns) + 0.5) + margin, height: cell.height * (CGFloat(size.rows) + 0.5))
        }
    }

    /// SwiftTerm no dice cuánto mide una letra, pero sí cuánto ocupa la terminal.
    private func measureGrid() -> Grid {
        let before = terminalDimensions
        resize(cols: 10, rows: 10)
        let small = getOptimalFrameSize().size
        resize(cols: 110, rows: 110)
        let large = getOptimalFrameSize().size
        resize(cols: before.cols, rows: before.rows)
        let cell = NSSize(width: (large.width - small.width) / 100, height: (large.height - small.height) / 100)
        return Grid(cell: cell, margin: max(0, small.width - cell.width * 10))
    }

    public override func setFrameSize(_ newSize: NSSize) {
        // Lo que ya pasó se dibuja con el tamaño que tenía: el de ahora se le da al terminar.
        if returning != nil, returning?.isSizing == false {
            returning?.wanted = newSize
            return
        }
        super.setFrameSize(newSize)
    }

    private func receive(_ event: GuardedProcess.Event) {
        switch event {
        case .returning(let start):
            outputOffset = start
            returning?.wasTrimmed = start > 0
        case .resized(let size):
            guard let grid = returning?.grid else { return }
            returning?.isSizing = true
            setFrameSize(grid.frame(for: size))
            returning?.isSizing = false
        case .prologue(let bytes):
            feed(byteArray: bytes[...])
        case .output(let bytes):
            if returning != nil { redraw(bytes) } else { receive(bytes[...]) }
        case .live:
            finishReturning()
        case .ended(let code):
            if returning != nil { finishReturning() }
            processDelegate?.terminalProcessTerminated(self, exitCode: code)
        case .unavailable:
            break
        }
    }

    private func redraw(_ bytes: [UInt8]) {
        if capturesStartupOutput { startupOutput.append(bytes[...]) }
        var rest = bytes[...]
        while let clear = returning?.clears.first, clear.offset < outputOffset + rest.count {
            returning?.clears.removeFirst()
            guard clear.offset >= outputOffset else { continue }
            let before = rest.prefix(clear.offset - outputOffset)
            draw(before, at: returning?.date ?? now())
            rest = rest.dropFirst(before.count)
            // Acá limpiaste la pantalla: la de antes queda en el scroll, como quedó en su momento.
            preserver.userPressedEnter(at: clear.date)
            returning?.date = clear.date
        }
        draw(rest, at: returning?.date ?? now())
    }

    private func finishReturning() {
        guard let done = returning else { return }
        returning = nil
        if let wanted = done.wanted { setFrameSize(wanted) }
        alphaValue = 1
        reading.update(isAway: isScrolledUp)
        // Las señales de mientras se rearmaba son viejas, salvo la última.
        if let signal = signal(in: programStatusRecords), signal.state != done.signal {
            processDelegate?.terminalProgramSignaled(self, signal: signal)
        }
        guard done.wasTrimmed, process.isRunning else { return }
        // Falta el principio: que el programa la dibuje de nuevo, como si le cambiaran el tamaño.
        var size = getWindowSize()
        guard size.ws_row > 2 else { return }
        size.ws_row -= 1
        process.resize(size)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.process.resize(self.getWindowSize())
            }
        }
    }

    /// Todo el texto de la terminal, con el scroll incluido (para copiar o guardar).
    func fullText() -> String {
        selectAll(nil)
        defer { selectNone() }
        return getSelection() ?? ""
    }

    public override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        // El margen del contenedor toma el fondo de la terminal (oscuro o claro).
        superview?.layer?.backgroundColor = nativeBackgroundColor.cgColor
    }

    // MARK: - Teclado

    /// Lo que Hive hace distinto de SwiftTerm con una tecla. Devuelve si se encargó. SwiftTerm no
    /// deja sobrescribir `keyDown` (no es `open`), así que esto lo llama un monitor de teclado de
    /// la app (`TerminalKeyMonitor`) antes de que la tecla le llegue a la terminal.
    @discardableResult
    func handleKeyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.contains(.command), !flags.contains(.control) else { return false }

        if event.keyCode == TerminalKeys.Code.pageUp || event.keyCode == TerminalKeys.Code.pageDown {
            scrollingByHand { keyDown(with: event) }
            return true
        }

        // Shift+Enter y ⌥Enter en un agente: salto de línea en el prompt (ESC CR en un solo envío).
        if preservesScrollbackOnClear,
           event.keyCode == TerminalKeys.Code.returnKey || event.keyCode == TerminalKeys.Code.keypadEnter,
           let bytes = TerminalKeys.modifiedReturn(shift: flags.contains(.shift), option: flags.contains(.option),
                                                   kittyActive: !keyboardEnhancementFlags.isEmpty) {
            send(bytes)
            return true
        }

        guard flags.contains(.option), optionKey == .characters else { return false }
        if let bytes = TerminalKeys.optionWordJump(keyCode: event.keyCode, shift: flags.contains(.shift),
                                                   kittyActive: !keyboardEnhancementFlags.isEmpty) {
            // ⌥← y ⌥→ saltan de a palabras (ESC b / ESC f, como Meta en Terminal.app e iTerm).
            send(bytes)
            return true
        }
        if event.keyCode == TerminalKeys.Code.space {
            // ⌥Espacio escribe un espacio común (no el espacio duro que rompe los comandos).
            send([0x20])
            return true
        }
        guard TerminalKeys.optionShouldCompose(keyCode: event.keyCode) else { return false }
        // Que macOS arme el carácter (ñ, á, @, [, |…) en lugar de mandar ESC y la tecla.
        let wasMeta = optionAsMetaKey
        optionAsMetaKey = false
        defer { optionAsMetaKey = wasMeta }
        keyDown(with: event)
        return true
    }

    /// Una tecla como si llegara del teclado: primero lo de Hive y, si no, SwiftTerm.
    func processKeyEvent(_ event: NSEvent) {
        if !handleKeyDown(event) { keyDown(with: event) }
    }

    /// Los ajustes que valen ahora.
    private var currentPreferences: TerminalPreferences {
        appliedPreferences ?? TerminalPreferences.read(preferencesDefaults)
    }

    /// Qué hace ⌥ según los ajustes.
    private var optionKey: TerminalPreferences.OptionKey { currentPreferences.optionKey }

    // MARK: - Rueda del mouse

    /// La rueda de un mouse avanza los renglones por paso de los ajustes. Devuelve si se encargó: el
    /// trackpad y el Magic Mouse (tienen fases de gesto o mandan píxeles) y los programas que toman el
    /// mouse quedan como los maneja SwiftTerm, que no deja sobrescribir `scrollWheel` (lo llama
    /// `TerminalWheelMonitor`).
    @discardableResult
    func handleScrollWheel(_ event: NSEvent) -> Bool {
        let delta = event.scrollingDeltaY
        // Con ⌥ la rueda mueve el scroll de la terminal aunque el programa use el mouse.
        guard delta != 0, currentMouseMode == .off || event.modifierFlags.contains(.option) else { return false }
        scrollBar?.reveal()
        guard event.phase.isEmpty, event.momentumPhase.isEmpty, !event.hasPreciseScrollingDeltas else { return false }
        // SwiftTerm multiplica y después redondea: con esta sensibilidad le da justo los renglones buscados.
        let lines = WheelScroll.lines(delta: delta, speed: currentPreferences.wheelSpeed)
        scrollSensitivity = CGFloat(lines) / delta
        defer { scrollSensitivity = 1 }
        scrollWheel(with: event)
        return true
    }

    private func scrollingByHand(_ body: () -> Void) {
        isScrollingByHand = true
        defer { isScrollingByHand = false }
        body()
    }

    /// Ir de un resultado de la búsqueda a otro.
    public override func performTextFinderAction(_ sender: Any?) {
        scrollingByHand { super.performTextFinderAction(sender) }
    }

    // MARK: - Seleccionar

    public override func mouseDown(with event: NSEvent) {
        // Con ⇧, el mouse vuelve a ser de la terminal.
        capturedPress = currentMouseMode == .off || event.modifierFlags.contains(.shift) ? nil : event.locationInWindow
        super.mouseDown(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: event)
        // Más de una letra: un clic con la mano temblando no es arrastrar.
        guard let start = capturedPress, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 12 else { return }
        capturedPress = nil
        onCapturedDrag?()
    }

    // MARK: - Pegar

    /// ⌘V: los archivos copiados en Finder pegan su ruta y una imagen sola, en un agente, se
    /// adjunta con Ctrl+V (ver `pasteSpecial`). Lo demás lo pega SwiftTerm.
    public override func paste(_ sender: Any) {
        pastingAsUser {
            if !pasteSpecial(from: NSPasteboard.general) { super.paste(sender) }
        }
    }

    // MARK: - Limpiar

    /// Borra la pantalla y el scroll y le manda Ctrl+L al proceso para que redibuje su prompt (en
    /// la salida de un comando, solo borra).
    /// En los agentes no se usa: el historial queda en el panel y ahí se limpia con /clear.
    @objc func clearTerminal(_ sender: Any?) {
        guard !preservesScrollbackOnClear else {
            NSSound.beep()
            return
        }
        feed(text: "\u{1B}[H\u{1B}[2J\u{1B}[3J")
        // El programa puede no contestar nada, o ya haber terminado: SwiftTerm no avisa que no quedó scroll.
        contentChanged()
        if !isCommandOutput { sendInput([0x0C]) }
    }

    /// A lo último, aunque ya esté ahí: SwiftTerm solo avisa si la vista se movió.
    func scrollToEnd() {
        scroll(toPosition: 1)
        reading.update(isAway: isScrolledUp)
    }

    private func contentChanged(newLines: Bool = false) {
        scrollBar?.contentChanged()
        reading.update(isAway: isScrolledUp, newLines: newLines)
    }

    public override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(clearTerminal(_:)):
            if preservesScrollbackOnClear {
                (item as? NSMenuItem)?.toolTip = String(localized: "Usá /clear: el historial sigue en el panel")
                return false
            }
            return true
        case #selector(openLinkFromMenu(_:)), #selector(copyLinkFromMenu(_:)), #selector(revealDirectoryFromMenu(_:)),
             #selector(biggerText(_:)), #selector(smallerText(_:)):
            return true
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    // MARK: - Menú contextual

    public override func menu(for event: NSEvent) -> NSMenu? {
        // Si el programa usa el mouse (vim, htop), el clic derecho es suyo.
        guard currentMouseMode == .off else { return nil }
        return TerminalContextMenu.menu(for: self, at: event.locationInWindow)
    }

    // MARK: - Apariencia

    /// Lo llama `TerminalTheme.apply`: desde ahí la terminal sigue sola los cambios de ajustes.
    func preferencesApplied(_ prefs: TerminalPreferences, from defaults: UserDefaults) {
        appliedPreferences = prefs
        preferencesDefaults = defaults
        appliedLightPalette = prefs.usesLightPalette(for: effectiveAppearance)
        if defaultsObserver == nil {
            defaultsObserver = TerminalDefaultsObserver { [weak self] in self?.reapplyPreferences() }
        }
    }

    /// Vuelve a leer los ajustes y aplica lo que cambió. No toca el color del cursor (es el del
    /// proyecto) y conserva la diferencia entre su letra y la preferencia (la esquinita de
    /// comandos va un punto más chica).
    func reapplyPreferences() {
        guard let previous = appliedPreferences else { return }
        let prefs = TerminalPreferences.read(preferencesDefaults)
        if prefs.fontSize != previous.fontSize || prefs.fontName != previous.fontName {
            let delta = Double(font.pointSize) - previous.fontSize
            let size = max(6, prefs.fontSize + delta)
            font = prefs.font(size: CGFloat(size))
        }
        if prefs.cursor != previous.cursor {
            setCursorStyle(prefs.cursor.style)
        }
        appliedPreferences = prefs
        applyPaletteIfNeeded()
    }

    private func applyPaletteIfNeeded() {
        guard let prefs = appliedPreferences else { return }
        let light = prefs.usesLightPalette(for: effectiveAppearance)
        guard light != appliedLightPalette else { return }
        appliedLightPalette = light
        TerminalTheme.applyColors(light ? .light : .dark, to: self)
        updateDropHighlight()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyPaletteIfNeeded()
    }

    // MARK: - LocalProcessDelegate (llega por la cola principal)

    nonisolated public func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        MainActor.assumeIsolated {
            processDelegate?.terminalProcessTerminated(self, exitCode: exitCode)
        }
    }

    /// El proceso no llegó a arrancar (por ejemplo, la carpeta no existe): se avisa como si
    /// hubiera terminado, así la sesión no queda «corriendo» sin proceso.
    nonisolated public func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        let report = { @MainActor [weak self] in
            guard let self else { return }
            self.feed(text: "\r\n  \(String(localized: "No pude abrir el proceso: \(String(describing: error))"))\r\n")
            self.processDelegate?.terminalProcessTerminated(self, exitCode: nil)
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { report() }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { report() } }
        }
    }

    nonisolated public func dataReceived(slice: ArraySlice<UInt8>) {
        MainActor.assumeIsolated { receive(slice) }
    }

    nonisolated public func getWindowSize() -> winsize {
        let dimensions = terminalDimensions
        return winsize(ws_row: UInt16(dimensions.rows), ws_col: UInt16(dimensions.cols), ws_xpixel: 0, ws_ypixel: 0)
    }

    /// Salida del proceso (pasa por el filtro de /clear si corresponde).
    func receive(_ slice: ArraySlice<UInt8>) {
        if capturesStartupOutput { startupOutput.append(slice) }
        onOutput?()
        // Mientras leés más arriba, un renglón nuevo cambia el lugar que ocupa lo que ves en el total.
        let place = reading.isAway ? [scrollPosition, scrollThumbsize] : nil
        defer { contentChanged(newLines: place.map { $0 != [scrollPosition, scrollThumbsize] } ?? false) }
        draw(slice, at: now())
    }

    /// `date`: cuándo salió.
    private func draw(_ slice: ArraySlice<UInt8>, at date: Date) {
        defer { outputOffset += slice.count }
        guard preservesScrollbackOnClear else {
            feed(byteArray: slice)
            return
        }
        let dimensions = terminalDimensions
        let kept = preserver.kept
        // Lo que quedó esperando del bloque anterior también es de esta vez.
        let start = outputOffset - preserver.pending.count
        feed(byteArray: preserver.process(slice, now: date, rows: dimensions.rows, cols: dimensions.cols)[...])
        if preserver.kept > kept { clears = clears.suffix(49) + [TerminalScreen.Clear(offset: start, date: date)] }
    }

    // MARK: - Respuestas automáticas

    /// Las respuestas de la terminal a las consultas del programa (posición del cursor, DA1,
    /// color de fondo, versión, flags de kitty) van directo al proceso: no son tipeo, así que no
    /// pasan por `onUserInput` (no marcan la sesión como vista ni «trabajando») ni por el filtro
    /// de /clear. Por acá también sale lo que se pega; eso sí es del usuario (ver `pastingAsUser`).
    nonisolated public override func send(source: Terminal, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        if Thread.isMainThread {
            MainActor.assumeIsolated { deliverFromTerminal(bytes[...]) }
        } else {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.deliverFromTerminal(bytes[...]) }
            }
        }
    }

    private func deliverFromTerminal(_ data: ArraySlice<UInt8>) {
        guard isPastingAsUser else {
            // Lo que el programa preguntó en su momento ya se le contestó.
            guard !isReturning else { return }
            writeToProcess(data)
            return
        }
        // Lo pegado sale de SwiftTerm con su lock tomado (no es recursivo: si quien escucha
        // `onUserInput` consulta la terminal, la app se cae). Se escribe ya, así ninguna tecla
        // se le adelanta, y el aviso de que el usuario escribió va un instante después, sin el lock.
        if TerminalInput.isSubmit(data) { preserver.userPressedEnter(at: now()) }
        writeToProcess(data)
        let bytes = Array(data)
        DispatchQueue.main.async { [weak self] in
            self?.onUserInput?(bytes[...])
        }
    }

    /// Mientras corre `body`, lo que SwiftTerm mande por el camino de las respuestas es un pegado
    /// del usuario (⌘V o soltar algo) y pasa por `onUserInput` como lo tipeado.
    func pastingAsUser(_ body: () -> Void) {
        let previous = isPastingAsUser
        isPastingAsUser = true
        defer { isPastingAsUser = previous }
        body()
    }

    private func writeToProcess(_ data: ArraySlice<UInt8>) {
        onProcessInput?(data)
        process.send(data)
    }

    // MARK: - TerminalViewDelegate

    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard !isReturning else { return }
        process.resize(getWindowSize())
        reading.update(isAway: isScrolledUp)
    }

    public func setTerminalTitle(source: TerminalView, title: String) {
        processDelegate?.terminalTitleChanged(self, title: title)
    }

    /// OSC 7501: el programa dice si trabaja, si espera algo tuyo o si se cortó. El registro principal no
    /// tiene id. Lo que Codex pregunta al arrancar va aparte (`startup/trust`, `startup/update`) y frena
    /// todo: manda hasta que lo contestás, que es cuando lo borra. Los demás son de sus subtareas.
    public func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {
        guard !isReturning, let signal = signal(in: records) else { return }
        processDelegate?.terminalProgramSignaled(self, signal: signal)
    }

    private func signal(in records: [TerminalProgramStatus]) -> AgentSignal? {
        let root = records.first { $0.id.isEmpty }.map { AgentSignal($0) }
        let question = records.last { $0.id.hasPrefix("startup/") && $0.state == .blocked }.map { AgentSignal($0, isStartup: true) }
        let answered = question == nil ? startupQuestion : nil
        startupQuestion = question
        if let question { return question }
        if let root, answered == nil || root.state != .idle { return root }
        return answered.map { AgentSignal(app: $0.app, state: .idle, isStartup: true) }
    }

    /// OSC 7: el shell avisa en qué carpeta está (para resolver los enlaces relativos). Cualquier
    /// texto que se imprima puede traer un OSC 7, así que solo vale una carpeta que existe.
    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let path = TerminalLink.directory(fromOSC7: directory), TerminalLink.diskKind(path) == .folder else { return }
        reportedDirectory = path
    }

    public func send(source: TerminalView, data: ArraySlice<UInt8>) {
        sendInput(data)
    }

    /// Entrada del usuario hacia el proceso.
    func sendInput(_ data: ArraySlice<UInt8>) {
        // Solo un Enter que manda cuenta para /clear: no ESC CR (Shift+Enter) ni lo pegado.
        if TerminalInput.isSubmit(data) { preserver.userPressedEnter(at: now()) }
        onUserInput?(data)
        writeToProcess(data)
    }

    /// La barra de desplazamiento de quien la muestra.
    private var scrollBar: TerminalScrollBar? { (superview as? TerminalHostView)?.scrollBar }

    public func scrolled(source: TerminalView, position: Double) {
        scrollBar?.scrolled(byHand: isScrollingByHand)
        reading.update(isAway: isScrolledUp)
    }
    public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    /// OSC 52: los programas pueden copiar al portapapeles. Leerlo no: queda el nil por defecto
    /// de SwiftTerm, que niega el pedido (si no, cualquier script se llevaría lo que copiaste).
    public func clipboardCopy(source: TerminalView, content: Data) {
        guard !isReturning, let text = String(data: content, encoding: .utf8) else { return }
        copy(text)
    }

    /// ⌘clic en un enlace: URLs al navegador, archivos al editor en su línea, carpetas a Finder.
    public func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let target = TerminalLink.resolve(link, cwd: workingDirectory, home: NSHomeDirectory()) else {
            NSSound.beep()
            return
        }
        open(target)
    }

    func open(_ target: TerminalLink.Target) {
        if let openLinkTarget {
            openLinkTarget(target)
            return
        }
        switch target {
        case .url(let url):
            NSWorkspace.shared.open(url)
        case .folder(let path):
            Self.showFolder(path)
        case .file(let path, let line, let column):
            // El proyecto se busca desde el archivo: puede estar fuera de la carpeta de la sesión.
            ExternalApps.openFile(path, line: line, column: column)
        }
    }

    /// Muestra una carpeta en Finder. Un paquete (una .app, aunque llegue por un enlace simbólico)
    /// se marca en su carpeta: abrirlo lanzaría la app, y la ruta la pudo escribir cualquier programa.
    static func showFolder(_ path: String) {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        if revealsBySelecting(path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Si la carpeta es un paquete que `NSWorkspace.open` ejecutaría en lugar de mostrar.
    static func revealsBySelecting(_ path: String) -> Bool {
        NSWorkspace.shared.isFilePackage(atPath: (path as NSString).resolvingSymlinksInPath)
    }

    /// La campana: SwiftTerm ya destella (bellStyle = .soundAndVisual). Si la terminal no está a
    /// la vista, además rebota el ícono del Dock, sin sonido.
    public func bell(source: TerminalView) {
        guard !isReturning else { return }
        guard let window, window.isVisible, window.isMainWindow, NSApp?.isActive == true else {
            NSApp?.requestUserAttention(.informationalRequest)
            return
        }
    }
}

/// Le pasa a la terminal con el foco cada tecla antes que nadie, para que `handleKeyDown`
/// decida qué hacer con ⌥ y con Shift+Enter (SwiftTerm no deja sobrescribir `keyDown`).
@MainActor
enum TerminalKeyMonitor {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated {
                (event.window?.firstResponder as? HiveTerminalView)?.handleKeyDown(event) ?? false
            }
            return handled ? nil : event
        }
    }
}

/// Le pasa la rueda del mouse a la terminal que está debajo del puntero, para que `handleScrollWheel`
/// le ponga la velocidad de los ajustes.
@MainActor
enum TerminalWheelMonitor {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let handled = MainActor.assumeIsolated {
                event.window.flatMap { terminal(at: event.locationInWindow, in: $0) }?.handleScrollWheel(event) ?? false
            }
            return handled ? nil : event
        }
    }

    /// La terminal que recibiría un evento en ese punto (nil si la tapa otra cosa).
    static func terminal(at point: NSPoint, in window: NSWindow) -> HiveTerminalView? {
        guard let content = window.contentView else { return nil }
        var view = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
        while let current = view {
            if let terminal = current as? HiveTerminalView { return terminal }
            view = current.superview
        }
        return nil
    }
}

/// Avisa cuando cambia algún UserDefaults del proceso. Se da de baja solo al liberarse.
private final class TerminalDefaultsObserver {
    private var token: NSObjectProtocol?

    init(_ onChange: @escaping @MainActor () -> Void) {
        token = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { onChange() }
        }
    }

    deinit {
        if let token { NotificationCenter.default.removeObserver(token) }
    }
}

extension AgentSignal {
    init(_ status: TerminalProgramStatus, isStartup: Bool = false) {
        let state: State = switch status.state {
        case .idle: .idle
        case .working: .working
        case .done: .done
        case .blocked: .blocked
        case .error: .error
        }
        let need: Need? = switch status.kind {
        case .permission: .permission
        case .question: .question
        case .auth: .auth
        case nil: nil
        }
        self.init(app: status.app ?? "", state: state, need: need, message: status.message, isStartup: isStartup)
    }
}
