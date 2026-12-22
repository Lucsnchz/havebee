import Foundation

/// Archivos que Hive instala para enterarse de lo que hacen los agentes.
public enum EventBridge {
    /// Puente de eventos. Lo invocan los hooks de Claude Code (payload por stdin) y el `notify`
    /// de Codex (payload como último argumento). Escribe un archivo `.evt` que Hive lee.
    /// Con `claude-status` hace de statusLine de Claude: guarda lo que manda Claude (contexto y límites)
    /// en usage/<sesión>.json y muestra un resumen, o el statusLine que ya tenías.
    public static let script = #"""
    #!/bin/sh
    # Hive: puente de eventos entre los agentes y la app. Generado automáticamente.
    dir="$HIVE_EVENTS_DIR"
    sid="$HIVE_SESSION_ID"
    src="$1"
    [ $# -gt 0 ] && shift
    if [ "$src" = "claude-status" ]; then
      input=$(cat)
      file=""
      if [ -n "$dir" ] && [ -n "$sid" ] && [ -d "$dir" ]; then
        udir="$dir/../usage"
        mkdir -p "$udir" 2>/dev/null
        tmp="$udir/.$sid.$$.tmp"
        if printf '%s' "$input" > "$tmp" 2>/dev/null && mv -f "$tmp" "$udir/$sid.json"; then file="$udir/$sid.json"; fi
      fi
      # Si ya tenías un statusLine, recibe lo mismo y se muestra el tuyo.
      if [ -n "$HIVE_USER_STATUSLINE" ]; then
        printf '%s' "$input" | /bin/sh -c "$HIVE_USER_STATUSLINE"
        exit 0
      fi
      [ -n "$file" ] || exit 0
      # Porcentaje redondeado sin printf %f (el de /bin/sh depende del idioma: 34.4 no es un número en es_AR).
      pct() {
        v=$(/usr/bin/plutil -extract "$1" raw -o - "$file" 2>/dev/null) || return 1
        case "$v" in ''|*[!0-9.]*) return 1 ;; esac
        i=${v%%.*}
        [ -n "$i" ] || i=0
        case "$v" in *.[5-9]*) i=$((i + 1)) ;; esac
        printf '%s' "$i"
      }
      line=""
      if v=$(pct context_window.used_percentage); then line="ctx $v%"; fi
      if v=$(pct rate_limits.five_hour.used_percentage); then line="${line:+$line · }5h $v%"; fi
      if v=$(pct rate_limits.seven_day.used_percentage); then line="${line:+$line · }sem $v%"; fi
      printf '%s' "$line"
      exit 0
    fi
    if [ -z "$dir" ] || [ -z "$sid" ] || [ ! -d "$dir" ]; then exit 0; fi
    tmp=$(mktemp "$dir/tmp.XXXXXX") || exit 0
    case "$src" in
      claude|grok)
        { printf '%s\t%s\t%s\t%s\n' "$sid" "$src" "$1" "$HIVE_LAUNCH_ID"; cat; } > "$tmp"
        ;;
      codex)
        payload=""
        for a in "$@"; do payload="$a"; done
        { printf '%s\t%s\t%s\t%s\n' "$sid" codex notify "$HIVE_LAUNCH_ID"; printf '%s' "$payload"; } > "$tmp"
        # Si el usuario ya tenía un notify configurado, lo seguimos llamando igual que antes.
        if [ $# -gt 1 ]; then ( "$@" >/dev/null 2>&1 & ); fi
        ;;
      *)
        rm -f "$tmp"; exit 0
        ;;
    esac
    mv "$tmp" "$tmp.evt"
    exit 0
    """#

    /// PostToolBatch llega cuando se resolvió toda una tanda de herramientas (aprobadas, rechazadas o
    /// vencidas): es la única señal de un permiso que se venció o que rechazó un control automático.
    /// Una versión de Claude que no lo conoce lo ignora y sigue mandando los demás.
    public static let claudeHookEvents = ["SessionStart", "UserPromptSubmit", "Notification", "Stop", "StopFailure",
                                          "PostToolBatch"]
    /// Eventos de herramientas: llevan `matcher: "*"` para que corran con todas.
    /// PermissionRequest avisa del permiso apenas aparece el diálogo (el Notification llega 6 s tarde).
    public static let claudeToolEvents = ["PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest"]

    /// Ajustes que se le pasan a Claude con `--settings`: hooks que llaman al puente.
    public static var claudeSettings: JSONValue {
        func hook(_ event: String) -> JSONValue {
            .object(["type": "command", "command": .string("\"${HIVE_EVENT_BIN:-true}\" claude \(event)"), "timeout": .number(10)])
        }
        var hooks: [String: JSONValue] = [:]
        for event in claudeHookEvents { hooks[event] = [.object(["hooks": [hook(event)]])] }
        for event in claudeToolEvents { hooks[event] = [.object(["matcher": "*", "hooks": [hook(event)]])] }
        return .object(["hooks": .object(hooks)])
    }

    /// Eventos de Grok Build que le interesan a Hive. StopCancelled: el turno terminó sin completarse
    /// (lo cortaste). Sin `matcher`, los de herramientas corren con todas. Una versión de Grok que no conozca
    /// alguno lo saltea.
    public static let grokEvents = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure",
                                    "PermissionDenied", "Notification", "Stop", "StopFailure", "StopCancelled"]

    /// Hooks personales de Grok (~/.grok/hooks/hive.json), con el mismo formato que los de Claude.
    public static var grokHooks: JSONValue {
        var hooks: [String: JSONValue] = [:]
        for event in grokEvents {
            let command = JSONValue.string("\"${HIVE_EVENT_BIN:-true}\" grok \(event)")
            hooks[event] = [.object(["hooks": [.object(["type": "command", "command": command, "timeout": .number(10)])]])]
        }
        return .object(["hooks": .object(hooks)])
    }

    /// Los mismos ajustes más el statusLine de Hive (uso de contexto y límites de Claude).
    public static var claudeSettingsWithUsage: JSONValue {
        guard case .object(var settings) = claudeSettings else { return claudeSettings }
        settings["statusLine"] = ["type": "command", "command": .string(#""${HIVE_EVENT_BIN:-true}" claude-status"#)]
        return .object(settings)
    }

    /// Unos ajustes de Claude para una segunda opinión. El modo plan solo no alcanza: con el modo automático
    /// disponible corre comandos sin preguntar, y si se pueden saltear los permisos, también edita. Así no tiene
    /// con qué editar, y te pregunta antes de cualquier comando que no sea de lectura.
    static func readOnly(_ settings: JSONValue) -> JSONValue {
        guard case .object(var settings) = settings else { return settings }
        settings["useAutoModeDuringPlan"] = false
        settings["permissions"] = ["deny": ["Edit", "Write", "NotebookEdit"], "disableBypassPermissionsMode": "disable"]
        return .object(settings)
    }

    /// Escribe los scripts y los ajustes de Claude (con y sin statusLine, los de una segunda opinión, y cada uno
    /// también con los permisos que se contestan desde el Inicio) en la carpeta de datos.
    public static func install(paths: HivePaths) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.eventsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.binDir, withIntermediateDirectories: true)
        for (script, url) in [(script, paths.eventBin), (PermissionBridge.script, paths.permissionBin)] {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        for (settings, url) in [(claudeSettings, paths.claudeSettings), (claudeSettingsWithUsage, paths.claudeSettingsWithUsage),
                                (readOnly(claudeSettings), paths.claudeReadOnlySettings),
                                (readOnly(claudeSettingsWithUsage), paths.claudeReadOnlySettingsWithUsage)] {
            for (settings, url) in [(settings, url), (PermissionBridge.answering(settings), paths.answeringPermissions(url))] {
                let data = try JSONSerialization.data(withJSONObject: settings.anyValue, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                try data.write(to: url, options: .atomic)
            }
        }
    }
}

/// Lee los eventos que deja el puente, en orden, y los borra.
public final class EventWatcher: @unchecked Sendable {
    private let directory: URL
    private let queue: DispatchQueue
    private let fallbackInterval: TimeInterval
    private let handler: @Sendable ([HiveEvent]) -> Void
    private let requiresAcknowledgement: Bool
    /// Protege `source`, `timer` y `inFlight`: el store confirma entregas desde el actor principal,
    /// mientras los archivos se leen en `queue`. Un evento se conserva hasta que el estado se guardó.
    private let lock = NSLock()
    private var source: DispatchSourceFileSystemObject?
    private var timer: DispatchSourceTimer?
    private var inFlight: [URL: HiveEvent] = [:]

    /// - Parameter fallbackInterval: cada cuánto se revisa la carpeta por si se perdió un aviso del sistema de archivos.
    public init(directory: URL, queue: DispatchQueue = .main, fallbackInterval: TimeInterval = 2,
                requiresAcknowledgement: Bool = false,
                handler: @escaping @Sendable ([HiveEvent]) -> Void) {
        self.directory = directory
        self.queue = queue
        self.fallbackInterval = fallbackInterval
        self.handler = handler
        self.requiresAcknowledgement = requiresAcknowledgement
    }

    deinit { stop() }

    /// La cola donde se leen los archivos y se llama a `handler`.
    public var queueLabel: String { queue.label }

    /// Empieza a mirar la carpeta. Llamarlo otra vez reemplaza lo anterior: nunca quedan dos fuentes.
    /// `keeping`: los lanzamientos que siguieron mientras Havebee no estaba. Lo que avisaron se entrega.
    public func start(keeping launches: Set<UUID> = []) {
        stop()
        purge(keeping: launches)
        lock.lock()
        defer { lock.unlock() }
        openSourceLocked()
        // Red de seguridad por si se pierde alguna notificación del sistema de archivos
        // (o si la carpeta todavía no existía).
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + fallbackInterval, repeating: fallbackInterval)
        timer.setEventHandler { [weak self] in self?.fallbackTick() }
        timer.resume()
        self.timer = timer
    }

    public func stop() {
        lock.lock()
        let (source, timer) = (self.source, self.timer)
        self.source = nil
        self.timer = nil
        lock.unlock()
        source?.cancel()
        timer?.cancel()
    }

    private func openSourceLocked() {
        guard source == nil else { return }
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: queue)
        source.setEventHandler { [weak self, weak source] in
            // Si borraron o movieron la carpeta, el respaldo la vuelve a abrir cuando exista.
            if let data = source?.data, !data.isDisjoint(with: [.delete, .rename]) { self?.dropSource(source) }
            self?.drain()
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    private func dropSource(_ stale: DispatchSourceFileSystemObject?) {
        lock.lock()
        guard let stale, source === stale else { lock.unlock(); return }
        source = nil
        lock.unlock()
        stale.cancel()
    }

    private func fallbackTick() {
        lock.lock()
        if timer != nil { openSourceLocked() }
        lock.unlock()
        drain()
    }

    /// Se llama después de reconciliar el pendiente de la ejecución anterior.
    public func purge(keeping launches: Set<UUID> = []) {
        lock.lock()
        defer { lock.unlock() }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            // Uno a medio escribir también puede ser de ellos.
            if !launches.isEmpty, file.pathExtension != "evt" || Self.event(in: file)?.launchId.map(launches.contains) == true { continue }
            try? FileManager.default.removeItem(at: file)
        }
        inFlight.removeAll()
    }

    /// Confirma solo este lote, nunca otro que ya esté encolado para el actor principal.
    public func acknowledge(_ events: [HiveEvent]) {
        lock.lock()
        defer { lock.unlock() }
        // Por fecha primero: pueden ser miles, si los agentes trabajaron con Havebee cerrada.
        let batch = Dictionary(grouping: events, by: \.date)
        let delivered = inFlight.filter { batch[$0.value.date]?.contains($0.value) == true }.map(\.key)
        for file in delivered {
            try? FileManager.default.removeItem(at: file)
            inFlight[file] = nil
        }
    }

    /// Antes de purgar al arrancar, permite reconciliar el trabajo pendiente con los últimos hooks.
    /// No consume los archivos ni entrega avisos de una ejecución vieja a terminales nuevas.
    public static func pendingEvents(in directory: URL) -> [HiveEvent] {
        var none: Set<String> = []
        return pendingEvents(in: directory, except: &none)
    }

    /// Los que no estén en `read`, que se lleva los nombres de los que devuelve.
    static func pendingEvents(in directory: URL, except read: inout Set<String>) -> [HiveEvent] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
                         includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        let fresh = files.filter { $0.pathExtension == "evt" && !read.contains($0.lastPathComponent) }
            .sorted { (modified($0), $0.lastPathComponent) < (modified($1), $1.lastPathComponent) }
        read.formUnion(fresh.map(\.lastPathComponent))
        return fresh.compactMap { event(in: $0) }
    }

    private static func event(in file: URL) -> HiveEvent? {
        guard let data = try? Data(contentsOf: file), var event = HiveEvent.parse(String(decoding: data, as: UTF8.self)) else { return nil }
        event.date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return event
    }

    /// Lee los `.evt` pendientes. Con confirmación explícita, los conserva hasta `acknowledge`;
    /// de lo contrario los borra al entregar. Devuelve el lote (útil para los tests).
    @discardableResult
    public func drain() -> [HiveEvent] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        let files = urls.filter { $0.pathExtension == "evt" }
            .sorted { (modified($0), $0.lastPathComponent) < (modified($1), $1.lastPathComponent) }
        guard !files.isEmpty else { return [] }
        var events: [HiveEvent] = []
        for file in files {
            if requiresAcknowledgement, lock.withLock({ inFlight[file] != nil }) { continue }
            guard let event = Self.event(in: file) else {
                try? fm.removeItem(at: file)
                continue
            }
            if requiresAcknowledgement { lock.withLock { inFlight[file] = event } }
            else { try? fm.removeItem(at: file) }
            events.append(event)
        }
        if !events.isEmpty { handler(events) }
        return events
    }
}
