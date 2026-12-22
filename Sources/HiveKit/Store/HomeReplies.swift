import AppKit
import HiveCore
import Observation

/// Las respuestas que escribís desde el Inicio. Vive en el store: si abrís una sesión y volvés, lo que
/// quedó a medio escribir sigue ahí.
@Observable @MainActor
final class HomeReplies {
    /// La tarjeta desplegada.
    private(set) var openId: UUID?
    /// Dónde estaba cada tarjeta al desplegarla: mientras escribís se quedan ahí.
    private(set) var places: HomeSessionGroups.Places?
    /// Lo escrito en la tarjeta desplegada. Aparte de los borradores, para que escribir no redibuje las demás.
    var text = ""
    /// El alto de la respuesta desplegada, una vez que se leyó.
    var answerHeight: CGFloat = 0
    /// Baja hasta el final de una tarjeta (lo pone el Inicio).
    @ObservationIgnored var reveal: (UUID) -> Void = { _ in }
    /// Si se está viendo hasta el final: mientras sea así, lo que crezca la tarjeta también queda a la vista. Si
    /// fuiste a mirar otra parte del Inicio, no te trae de vuelta hasta que escribas.
    @ObservationIgnored private var followsEnd = true
    @ObservationIgnored private var fit: Fit?
    @ObservationIgnored private let currentEvent: () -> NSEvent?
    private var drafts: [UUID: String] = [:]
    /// La hoja «Responder a varias», y lo que escribiste ahí: cerrarla no lo borra.
    var showsMany = false
    var manyText = "" { didSet { if Self.isMeaningful(manyText) != hasManyText { hasManyText.toggle() } } }
    /// Aparte del texto, para que escribir en la hoja no redibuje el Inicio.
    private(set) var hasManyText = false
    /// Las guardadas, que quedan en los ajustes de la app.
    var saved: SavedReplies { didSet { if saved != oldValue { defaults.set(saved.items, forKey: Self.savedKey) } } }
    static let savedKey = "savedReplies"
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults, currentEvent: @escaping () -> NSEvent? = { nil }) {
        self.defaults = defaults
        self.currentEvent = currentEvent
        saved = SavedReplies(saved: defaults.stringArray(forKey: Self.savedKey))
    }

    func open(_ id: UUID, places: HomeSessionGroups.Places) {
        guard openId != id else { return }
        close()
        openId = id
        self.places = places
        text = drafts.removeValue(forKey: id) ?? ""
    }

    /// Pliega la tarjeta y guarda lo que quedó escrito.
    func close() {
        if let openId, Self.isMeaningful(text) { drafts[openId] = text }
        openId = nil
        places = nil
        text = ""
        answerHeight = 0
        followsEnd = true
        fit = nil
    }

    /// Lo que hace un clic en una tarjeta, salvo que sea el segundo de un doble clic: el primero ya la desplegó o
    /// la plegó, así que cae en lo que quedó en ese lugar, como el encabezado, que abre la sesión, o «Mandar».
    func click(_ action: () -> Void) {
        if let event = currentEvent(), TerminalHostView.isRecentClick(event), event.clickCount > 1 { return }
        action()
    }

    /// Si contestar un permiso fue a propósito: ni una tecla, ni el segundo de un doble clic, ni un clic de antes de
    /// `ready` (la app pudo estar trabada y atenderlo recién ahora).
    func isDeliberate(since ready: TimeInterval, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard now >= ready else { return false }
        guard let event = currentEvent() else { return true }
        switch event.type {
        case .keyDown, .keyUp: return now - event.timestamp > 1
        // VoiceOver aprieta el botón sin mandar ningún evento: el último puede ser un clic viejo.
        case .leftMouseDown, .leftMouseUp: return NSWorkspace.shared.isVoiceOverEnabled || (event.clickCount == 1 && event.timestamp >= ready)
        default: return true
        }
    }

    /// Cuánto mide la tarjeta desplegada y cuánto de ella queda más abajo que la ventana.
    struct Fit: Equatable {
        let height: CGFloat
        let hidden: CGFloat
    }

    /// Cambió de alto (se leyó la respuesta, creció lo que escribís, apareció por qué no se puede mandar) o de
    /// lugar (moviste el Inicio).
    func fits(_ new: Fit) {
        defer { fit = new }
        if new.height == fit?.height {
            followsEnd = new.hidden < 1
        } else if followsEnd, new.hidden > 0, let openId {
            reveal(openId)
        }
    }

    /// Escribiste en el campo.
    func wrote() {
        guard !followsEnd, let openId else { return }
        followsEnd = true
        reveal(openId)
    }

    func hasDraft(_ id: UUID) -> Bool { id == openId ? Self.isMeaningful(text) : drafts[id] != nil }

    static func isMeaningful(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

extension AppStore {
    /// Si a esta sesión se le puede contestar desde el Inicio.
    func replyGate(_ id: UUID) -> ReplyGate {
        guard let rt = runtimes[id], !rt.isStopping, !rt.isSwitchingAgent else { return .closed }
        // El aviso de Codex solo cuenta los turnos terminados: que pide permiso lo dice con la señal de la
        // terminal, y una versión que no la mande se vería en «Tu turno».
        let tellsPermission = rt.kind == .codex ? rt.turnSignal != nil : rt.kind.reportsConversation && rt.hooksSeen
        return ReplyGate(status: rt.status, running: rt.kind.isAgent && rt.isRunning, tellsPermission: tellsPermission,
                         hasUnsentText: rt.draft.hasAnyLetter)
    }

    /// Manda `text` a las que lo pueden recibir en este momento, sin sacarte de donde estás. Devuelve cuáles fueron.
    @discardableResult
    func reply(_ text: String, to ids: [UUID]) -> [UUID] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        return ids.filter { replyGate($0) == .open && ReplySender.send(text, sessionId: $0, store: self) == .typed }
    }

    /// Manda lo escrito en la tarjeta desplegada y la pliega. Si ya no se puede, no cambia nada.
    func sendHomeReply() {
        guard let id = homeReplies.openId, !reply(homeReplies.text, to: [id]).isEmpty else { return }
        homeReplies.text = ""
        homeReplies.close()
    }

    /// Dónde va ahora cada sesión en el Inicio.
    var homePlaces: HomeSessionGroups.Places {
        HomeSessionGroups.Places(projects, status: { runtimes[$0]?.status }, unseen: { runtimes[$0]?.unseen == true },
                                 news: { runtimes[$0]?.news?.date })
    }

    /// Despliega la tarjeta con la respuesta entera: leerla ahí cuenta como haberla visto.
    func openHomeReply(_ id: UUID) {
        homeReplies.open(id, places: homePlaces)
        if let rt = runtimes[id], rt.status != .attention { markSeen(rt) }
    }

    /// Un agente abierto, con si puede recibir una respuesta ahora.
    struct ReplyCandidate: Identifiable {
        let item: HomeSessionGroups.Item
        let gate: ReplyGate
        /// Se cortó por un error: contestarle lo mismo que a las demás casi nunca es lo que querés.
        let failed: Bool
        var id: UUID { item.id }
    }

    /// Los agentes abiertos, primero los más recientes.
    var replyCandidates: [ReplyCandidate] {
        HomeSessionGroups.items(projects).compactMap { item in
            let gate = replyGate(item.id)
            return gate == .closed ? nil : ReplyCandidate(item: item, gate: gate, failed: runtimes[item.id]?.status == .failed)
        }
    }

    /// Manda lo escrito en «Responder a varias» a `ids` y cierra la hoja. Si ninguna lo pudo recibir, queda abierta.
    func sendToMany(_ ids: [UUID]) {
        let sent = Set(reply(homeReplies.manyText, to: ids))
        guard !sent.isEmpty else { return }
        homeReplies.showsMany = false
        homeReplies.manyText = ""
        let missed = ids.filter { !sent.contains($0) }.compactMap { sessionContext($0)?.session.name }
        let went = sent.count == 1 ? String(localized: "Tu respuesta fue a una sesión.") : String(localized: "Tu respuesta fue a \(sent.count) sesiones.")
        showNotice(missed.isEmpty ? went : String(localized: "\(went) \(String(localized: "No la recibió \(NameList.text(missed))."))"))
    }
}
