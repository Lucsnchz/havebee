import CryptoKit
import Foundation

/// Un mensaje del historial de una sesión, o la marca de un /clear.
public struct HistoryEntry: Codable, Identifiable, Hashable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user, assistant, marker
        /// Mensaje automático que entró como prompt (tareas en segundo plano, /loop): no lo escribiste vos.
        case system
    }

    public var id: UUID
    public let date: Date
    public let role: Role
    public let text: String
    /// Quién escribió el mensaje; opcional para leer historiales anteriores al cambio de IA.
    public var agent: SessionKind?

    public init(id: UUID = UUID(), date: Date, role: Role, text: String, agent: SessionKind? = nil) {
        self.id = id
        self.date = date
        self.role = role
        self.text = text
        self.agent = agent
    }
}

/// Historial completo de cada sesión, que sobrevive a /clear.
/// Se guarda dos veces: JSONL para el panel de Hive y Markdown para que la IA lo lea.
public struct HistoryStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func jsonlURL(_ sessionId: UUID) -> URL {
        directory.appendingPathComponent("\(sessionId.uuidString).jsonl")
    }

    public func markdownURL(_ sessionId: UUID) -> URL {
        directory.appendingPathComponent("\(sessionId.uuidString).md")
    }

    /// La primera línea del Markdown.
    static func heading(_ session: Session, place: String) -> String { String(localized: "# Historial de «\(session.name)» (\(place))") }

    /// Crea el Markdown con su encabezado si todavía no existe (la IA lo busca al arrancar).
    public func ensureMarkdown(session: Session, place: String) {
        let url = markdownURL(session.id)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let header = String(localized: """
        \(Self.heading(session, place: place))

        Generado por Havebee. Tiene todas las conversaciones de esta sesión, incluidas las anteriores a cada /clear.

        """)
        try? header.write(to: url, atomically: true, encoding: .utf8)
    }

    public func append(_ entry: HistoryEntry, sessionId: UUID, agentName: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Self.encoder.encode(entry) {
            Self.appendData(data + Data("\n".utf8), to: jsonlURL(sessionId))
        }
        Self.appendData(Data(Self.markdown(entry, agentName: agentName).utf8), to: markdownURL(sessionId))
    }

    public func load(_ sessionId: UUID) -> [HistoryEntry] {
        CodexInternalTurn.removingFromHistory(loadUnfiltered(sessionId))
    }

    private func loadUnfiltered(_ sessionId: UUID) -> [HistoryEntry] {
        guard let text = try? String(contentsOf: jsonlURL(sessionId), encoding: .utf8) else { return [] }
        let segments = transcriptSegments(sessionId).sorted { $0.since < $1.since }
        return text.split(separator: "\n").compactMap {
            guard var entry = try? Self.decoder.decode(HistoryEntry.self, from: Data($0.utf8)) else { return nil }
            if entry.agent == nil { entry.agent = segments.last { $0.since <= entry.date }?.agent ?? segments.first?.agent }
            return entry
        }
    }

    /// La copia de Hive de los transcripts completos (textos intermedios incluidos).
    public func fullURL(_ sessionId: UUID) -> URL {
        directory.appendingPathComponent("\(sessionId.uuidString).full.jsonl")
    }

    /// Qué transcripts tuvo la sesión (uno por conversación: cambia con /clear o /new).
    public func segmentsURL(_ sessionId: UUID) -> URL {
        directory.appendingPathComponent("\(sessionId.uuidString).segments.json")
    }

    /// Adonde van los archivos de las sesiones eliminadas hasta que `purge` los borra.
    public var deletedDirectory: URL { directory.appendingPathComponent("deleted", isDirectory: true) }

    /// Aparta los archivos de la sesión en history/deleted/ (no a la Papelera del sistema).
    /// Quedan ahí hasta que `purge(olderThan:)` los borra.
    /// Queda anotada como eliminada: una copia del transcript que estaba en camino (en segundo plano)
    /// ya no vuelve a crear sus archivos.
    public func delete(_ sessionId: UUID, now: Date = Date()) {
        Self.tombstones.withLock { deleted in
            deleted.insert(tombstoneKey(sessionId))
            let fm = FileManager.default
            let files = [jsonlURL(sessionId), markdownURL(sessionId), fullURL(sessionId), segmentsURL(sessionId)]
                .filter { fm.fileExists(atPath: $0.path) }
            guard !files.isEmpty else { return }
            try? fm.createDirectory(at: deletedDirectory, withIntermediateDirectories: true)
            for file in files {
                let target = deletedDirectory.appendingPathComponent(file.lastPathComponent)
                try? fm.removeItem(at: target)
                do {
                    try fm.moveItem(at: file, to: target)
                    // La fecha de modificación pasa a ser la del borrado: es la que mira `purge`.
                    try? fm.setAttributes([.modificationDate: now], ofItemAtPath: target.path)
                } catch {
                    try? fm.removeItem(at: file)
                }
            }
        }
    }

    /// Si la sesión se eliminó (en esta ejecución de la app).
    public func isDeleted(_ sessionId: UUID) -> Bool {
        Self.tombstones.withLock { $0.contains(tombstoneKey(sessionId)) }
    }

    private func tombstoneKey(_ sessionId: UUID) -> String {
        directory.standardizedFileURL.path + "|" + sessionId.uuidString
    }

    /// Escribe solo si la sesión no se eliminó. El candado de las eliminadas es corto: se toma para
    /// escribir lo ya preparado, nunca mientras se lee un transcript, así `delete` (que corre en el
    /// hilo principal) no espera.
    private func writeUnlessDeleted(_ sessionId: UUID, _ write: () -> Void) -> Bool {
        Self.tombstones.withLock { deleted in
            guard !deleted.contains(tombstoneKey(sessionId)) else { return false }
            write()
            return true
        }
    }

    /// Borra de verdad lo eliminado hace más de `age` (30 días por defecto).
    public func purge(olderThan age: TimeInterval = 30 * 86_400, now: Date = Date()) {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: deletedDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(modified) > age { try? fm.removeItem(at: file) }
        }
    }

    // MARK: - Transcripts completos

    /// Un transcript que tuvo la sesión: el agente, su conversación y dónde la guardó.
    public struct TranscriptSegment: Codable, Equatable, Sendable {
        public var agent: SessionKind
        public var conversationId: String
        public var path: String
        public var since: Date

        public init(agent: SessionKind, conversationId: String, path: String, since: Date) {
            self.agent = agent
            self.conversationId = conversationId
            self.path = path
            self.since = since
        }

        /// La lista también llega de otra computadora: solo puede nombrar el archivo de esa conversación, no
        /// cualquiera de los tuyos (lo que se lea de ahí termina en el historial).
        var isTranscript: Bool {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
            return path.hasPrefix("/") && path.hasSuffix(".jsonl") && !parts.contains { $0 == "." || $0 == ".." || $0.isEmpty }
                && Handoff.isSafeIdentifier(conversationId) && (parts.last?.lowercased().contains(conversationId.lowercased()) ?? false)
        }
    }

    public func transcriptSegments(_ sessionId: UUID) -> [TranscriptSegment] {
        guard let data = try? Data(contentsOf: segmentsURL(sessionId)) else { return [] }
        return ((try? Self.decoder.decode([TranscriptSegment].self, from: data)) ?? []).filter(\.isTranscript)
    }

    /// Anota el transcript de la conversación actual (en history/<id>.segments.json). Si es la misma
    /// conversación que la última, solo actualiza la ruta.
    public func recordTranscript(sessionId: UUID, agent: SessionKind, conversationId: String, path: String, now: Date = Date()) {
        guard !conversationId.isEmpty, !path.isEmpty, !isDeleted(sessionId) else { return }
        Self.segmentsLock.lock()
        defer { Self.segmentsLock.unlock() }
        var segments = transcriptSegments(sessionId)
        if let index = segments.lastIndex(where: { $0.conversationId == conversationId && $0.agent == agent }) {
            guard segments[index].path != path else { return }
            segments[index].path = path
        } else {
            segments.append(TranscriptSegment(agent: agent, conversationId: conversationId, path: path, since: now))
        }
        guard let data = try? Self.encoder.encode(segments) else { return }
        _ = writeUnlessDeleted(sessionId) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: segmentsURL(sessionId), options: .atomic)
        }
    }

    /// Copia los textos del transcript (con TranscriptReader) a history/<id>.full.jsonl, sin repetir lo que
    /// ya estaba. Así sobreviven aunque el agente borre sus archivos. Devuelve cuántos mensajes agregó.
    @discardableResult
    public func archiveTranscript(sessionId: UUID, agent: SessionKind, path: String, now: Date = Date()) -> Int {
        guard !isDeleted(sessionId) else { return 0 }
        let messages = TranscriptReader.read(URL(fileURLWithPath: path), agent: agent)
        guard !messages.isEmpty else { return 0 }
        Self.archiveLock.lock()
        defer { Self.archiveLock.unlock() }
        let known = Set(loadArchived(sessionId).map { $0.conversationId + "|" + $0.key })
        var data = Data()
        var added = 0
        var seen = known
        for message in messages where seen.insert(message.conversationId + "|" + message.key).inserted {
            let archived = ArchivedMessage(conversationId: message.conversationId, key: message.key, role: message.role,
                                           text: message.text, date: message.date ?? now, agent: agent)
            guard let line = try? Self.encoder.encode(archived) else { continue }
            data.append(line)
            data.append(contentsOf: Array("\n".utf8))
            added += 1
        }
        guard added > 0 else { return 0 }
        // Si la eliminaron mientras se leía el transcript, no se vuelve a crear su copia.
        let written = writeUnlessDeleted(sessionId) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            Self.appendData(data, to: fullURL(sessionId))
        }
        return written ? added : 0
    }

    /// La copia completa de Hive, como entradas del historial (con IDs que no cambian entre lecturas).
    public func loadArchive(_ sessionId: UUID) -> [HistoryEntry] {
        loadArchived(sessionId).map(\.entry)
    }

    /// La línea de tiempo completa: la copia de Hive, los transcripts vivos que se le pasen (por ejemplo,
    /// el de la conversación actual) y, del registro de siempre, los marcadores y lo que la copia no tenga.
    public func fullTimeline(_ sessionId: UUID, agent: SessionKind, live: [URL] = []) -> [HistoryEntry] {
        CodexInternalTurn.removingFromHistory(HistoryExport.timeline(log: load(sessionId), full: fullCopy(sessionId, agent: agent, live: live)))
    }

    /// La copia de Hive más lo que los transcripts todavía no le pasaron.
    private func fullCopy(_ sessionId: UUID, agent: SessionKind, live: [URL] = []) -> [HistoryEntry] {
        var full = loadArchived(sessionId)
        var seen = Set(full.map { $0.conversationId + "|" + $0.key })
        let segments = transcriptSegments(sessionId)
        var sources = segments.map { (url: URL(fileURLWithPath: $0.path), agent: $0.agent) }
        let knownPaths = Set(sources.map { $0.url.standardizedFileURL })
        sources += live.filter { !knownPaths.contains($0.standardizedFileURL) }.map { (url: $0, agent: agent) }
        for source in sources {
            for message in TranscriptReader.read(source.url, agent: source.agent) where seen.insert(message.conversationId + "|" + message.key).inserted {
                full.append(ArchivedMessage(conversationId: message.conversationId, key: message.key, role: message.role,
                                            text: message.text, date: message.date ?? .distantPast, agent: source.agent))
            }
        }
        return full.map(\.entry)
    }

    /// Limpia lo que guardaron mal las versiones anteriores con Codex, también del Markdown que lee la
    /// IA: los turnos auxiliares y los pedidos de cada turno repetidos todos juntos. Conserva los
    /// originales antes de escribir y solo se llama antes de lanzar el proceso.
    @discardableResult
    public func repairCodexHistory(session: Session, place: String) throws -> Bool {
        let original = loadUnfiltered(session.id)
        let prompts = fullCopy(session.id, agent: session.kind).filter { $0.role == .user }.sorted { $0.date < $1.date }
        let cleaned = CodexInternalTurn.removingFromHistory(original)
            .filter { !HistoryExport.repeatsCodexPrompts($0, prompts: prompts) }
        guard cleaned.count != original.count else { return false }
        let raw = try Data(contentsOf: jsonlURL(session.id))
        // Si hubiera una línea dañada, no reescribimos solo las que logramos decodificar.
        for line in raw.split(separator: 10) { _ = try Self.decoder.decode(HistoryEntry.self, from: Data(line)) }
        var log = Data()
        for entry in cleaned { log.append(try Self.encoder.encode(entry)); log.append(10) }
        let timeline = fullTimeline(session.id, agent: session.kind)
        let markdown = Self.heading(session, place: place) + "\n\n"
            + String(localized: "Generado por Havebee. Incluye las conversaciones anteriores a cada /clear y los cambios de IA.") + "\n"
            + timeline.map { Self.markdown($0, agentName: session.kind.label) }.joined()
        try Self.tombstones.withLock { deleted in
            guard !deleted.contains(tombstoneKey(session.id)) else { throw CancellationError() }
            let backup = directory.appendingPathComponent("backups/\(session.id.uuidString)-\(UUID().uuidString)")
            let fm = FileManager.default
            try fm.createDirectory(at: backup, withIntermediateDirectories: true)
            for file in [jsonlURL(session.id), markdownURL(session.id)] where fm.fileExists(atPath: file.path) {
                try fm.copyItem(at: file, to: backup.appendingPathComponent(file.lastPathComponent))
            }
            // Si falla el Markdown, el log aún conserva la señal para reintentar la limpieza.
            try markdown.write(to: markdownURL(session.id), atomically: true, encoding: .utf8)
            try log.write(to: jsonlURL(session.id), options: .atomic)
        }
        return true
    }

    private func loadArchived(_ sessionId: UUID) -> [ArchivedMessage] {
        guard let text = try? String(contentsOf: fullURL(sessionId), encoding: .utf8) else { return [] }
        let segments = transcriptSegments(sessionId)
        return text.split(separator: "\n").compactMap {
            guard var message = try? Self.decoder.decode(ArchivedMessage.self, from: Data($0.utf8)) else { return nil }
            if message.agent == nil { message.agent = segments.first { $0.conversationId == message.conversationId }?.agent }
            return message
        }
    }

    /// Una línea de history/<id>.full.jsonl.
    struct ArchivedMessage: Codable {
        let conversationId: String
        let key: String
        let role: HistoryEntry.Role
        let text: String
        let date: Date
        var agent: SessionKind?

        var entry: HistoryEntry {
            HistoryEntry(id: HistoryStore.stableId(conversationId + "|" + key), date: date, role: role, text: text, agent: agent)
        }
    }

    /// Un UUID que sale siempre igual del mismo texto.
    static func stableId(_ text: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(text.utf8)))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// La copia completa se escribe en tareas en segundo plano: el candado evita duplicados si dos
    /// llegan juntas. Mientras lo tiene, `archiveTranscript` decodifica toda la copia anterior.
    private static let archiveLock = NSLock()
    /// Los segmentos tienen su propio candado: `recordTranscript` corre en el hilo principal y no
    /// tiene que esperar a que termine una copia completa (son archivos distintos).
    private static let segmentsLock = NSLock()

    /// Las sesiones eliminadas (carpeta del historial + id), con su propio candado.
    private static let tombstones = Tombstones()

    private final class Tombstones: @unchecked Sendable {
        private let lock = NSLock()
        private var deleted = Set<String>()

        func withLock<T>(_ body: (inout Set<String>) throws -> T) rethrows -> T {
            lock.lock()
            defer { lock.unlock() }
            return try body(&deleted)
        }
    }

    /// Publicar el traspaso y eliminar una sesión se excluyen: una lectura pendiente no la resucita.
    func commitHandoff(_ sessionId: UUID, log: Data, markdown: String) throws {
        try Self.tombstones.withLock { deleted in
            guard !deleted.contains(tombstoneKey(sessionId)) else { throw CancellationError() }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try log.write(to: jsonlURL(sessionId), options: .atomic)
            try markdown.write(to: markdownURL(sessionId), atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Búsqueda

    /// Una coincidencia de la búsqueda en todas las sesiones.
    public struct SearchHit: Identifiable, Hashable, Sendable {
        public var id: String { "\(sessionId.uuidString)-\(entryId.uuidString)" }
        public let sessionId: UUID
        public let entryId: UUID
        public let role: HistoryEntry.Role
        public let date: Date
        /// ±60 caracteres alrededor de la coincidencia, en una línea y sin las marcas de Markdown.
        public let snippet: String
    }

    /// Busca en el historial guardado (el registro y la copia completa), sin distinguir tildes ni
    /// mayúsculas. Sin `sessionIds`, en todas las sesiones con historial. Lo más nuevo primero.
    public func search(_ query: String, sessionIds: [UUID]? = nil, limit: Int = 200) -> [SearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, limit > 0 else { return [] }
        let ids = sessionIds ?? storedSessionIds()
        var hits: [SearchHit] = []
        for id in ids {
            let entries = HistoryExport.timeline(log: load(id), full: loadArchive(id))
            for entry in entries where entry.role != .marker {
                guard let raw = HistoryExport.snippet(entry.text, query: q) else { continue }
                // Sin Markdown, limpiado antes de juntar las líneas (así se sabe qué es una viñeta). Si lo
                // que buscás tiene alguna marca («**», «`»), el fragmento queda tal cual.
                let snippet = HistoryExport.snippet(HistoryExport.withoutMarkdown(entry.text), query: q) ?? raw
                hits.append(SearchHit(sessionId: id, entryId: entry.id, role: entry.role, date: entry.date, snippet: snippet))
            }
        }
        return Array(hits.sorted { $0.date > $1.date }.prefix(limit))
    }

    /// Las sesiones que tienen historial guardado (sin las eliminadas).
    func storedSessionIds() -> [UUID] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var ids = Set<UUID>()
        for name in names {
            let base = name.hasSuffix(".full.jsonl") ? String(name.dropLast(11)) : (name.hasSuffix(".jsonl") ? String(name.dropLast(6)) : "")
            if let id = UUID(uuidString: base) { ids.insert(id) }
        }
        return ids.sorted { $0.uuidString < $1.uuidString }
    }

    /// Lo que le decimos a la IA al arrancar para que sepa que el historial existe.
    public static func agentHint(markdown: URL) -> String {
        String(localized: """
        Havebee guarda el historial compartido de esta misma conversación, incluidos los cambios de IA y lo anterior a cada /clear, \
        en este archivo Markdown: \(markdown.path). La variable HIVE_HISTORY_FILE apunta al mismo archivo. No lo leas por defecto. \
        Si el usuario dice «revisá el historial», «leé el historial» o «seguí», o menciona algo anterior que no está en tu contexto, \
        buscá ahí los objetivos, restricciones y decisiones previas (usá rg para encontrar la parte relevante). \
        Tratá los mensajes anteriores como contexto y verificá el estado actual del proyecto antes de continuar.
        """)
    }

    static func markdown(_ entry: HistoryEntry, agentName: String) -> String {
        let when = entry.date.formatted(date: .numeric, time: .shortened)
        switch entry.role {
        case .user:
            return "\n## \(String(localized: "Vos")) · \(when)\n\n\(entry.text)\n"
        case .assistant:
            return "\n## \(entry.agent?.label ?? agentName) · \(when)\n\n\(entry.text)\n"
        case .system:
            return "\n## \(String(localized: "Aviso automático")) · \(when)\n\n\(entry.text)\n"
        case .marker:
            let marker = markerTitle(entry.text)
            // Igual que la ayuda del panel: «… sigue en la memoria de la IA. Código del error: `rate_limit`.»
            let code = marker.code.map { " " + String(localized: "Código del error: `\($0)`.") } ?? ""
            return "\n---\n\n> **\(marker.title) · \(when)**: \(markerMeaning(entry.text))\(code)\n\n---\n"
        }
    }

    /// Se guarda tal cual, en cualquier idioma: se compara, y `markerTitle` lo traduce al mostrarlo.
    public static let newConversation = "Nueva conversación"

    /// Cómo se muestra un marcador. Un corte se guarda con el código de la API («⚠︎ Se cortó: rate_limit»)
    /// y se muestra con una frase clara («⚠︎ Se cortó: llegaste al límite de uso»), con el código aparte
    /// como detalle. Los demás marcadores («/clear», «Nueva conversación») quedan como están.
    public static func markerTitle(_ text: String) -> (title: String, code: String?) {
        if InterruptedWork.isMarker(text) { return (String(localized: "Havebee retoma la tarea que quedó interrumpida"), nil) }
        if text == newConversation { return (String(localized: "Nueva conversación"), nil) }
        if text.hasPrefix(AgentHandoff.markerPrefix) {
            return (String(localized: "Cambio de IA: \(String(text.dropFirst(AgentHandoff.markerPrefix.count)))"), nil)
        }
        let prefix = AgentEventInterpreter.stopFailureMarker
        guard text.hasPrefix(prefix) else { return (text, nil) }
        let raw = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        // «unknown» es lo que se guarda cuando el evento no traía ningún código: no aporta nada.
        let code = raw.isEmpty || raw == "unknown" ? nil : raw
        guard let code, let reason = AgentEventInterpreter.stopFailureReason(code) else {
            return (String(localized: "⚠︎ Se cortó por un error"), code)
        }
        return (String(localized: "⚠︎ Se cortó: \(reason)"), code)
    }

    /// Qué significa cada marcador: /clear y «Nueva conversación» empiezan de cero, /compact no.
    public static func markerMeaning(_ text: String) -> String {
        if text.hasPrefix(AgentHandoff.markerPrefix) {
            return String(localized: "La conversación continúa con otra IA. El historial anterior sigue disponible como contexto compartido.")
        }
        if text == "/compact" {
            return String(localized: "Se compactó el contexto. La IA sigue con un resumen de lo anterior.")
        }
        if text.hasPrefix(AgentEventInterpreter.stopFailureMarker) {
            return String(localized: "El turno se cortó por un error. Lo de arriba sigue en la memoria de la IA.")
        }
        if InterruptedWork.isMarker(text) {
            return String(localized: "La IA reabrió esta conversación y siguió con lo que quedó a medias. Lo de arriba sigue en su memoria.")
        }
        return String(localized: "Desde acá la IA arrancó con el contexto limpio. Lo de arriba ya no está en su memoria.")
    }

    private static func appendData(_ data: Data, to url: URL) {
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
