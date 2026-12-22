import Foundation
import HiveCore
import Observation

/// Las respuestas que escribís desde el Inicio. Vive en el store: si abrís una sesión y volvés, lo que
/// quedó a medio escribir sigue ahí.
@Observable @MainActor
final class HomeReplies {
    /// La tarjeta desplegada.
    private(set) var openId: UUID?
    /// El estado que tenía al desplegarla: mientras escribís se queda en su grupo, aunque cambie.
    private(set) var heldStatus: SessionStatus?
    /// Lo escrito en la tarjeta desplegada. Aparte de los borradores, para que escribir no redibuje las demás.
    var text = ""
    /// El alto de la respuesta desplegada, una vez que se leyó: recién ahí se sabe si la tarjeta entra en la ventana.
    var answerHeight: CGFloat = 0
    private var drafts: [UUID: String] = [:]

    func open(_ id: UUID, status: SessionStatus?) {
        guard openId != id else { return }
        close()
        openId = id
        heldStatus = status
        text = drafts.removeValue(forKey: id) ?? ""
    }

    /// Pliega la tarjeta y guarda lo que quedó escrito.
    func close() {
        if let openId, Self.isMeaningful(text) { drafts[openId] = text }
        openId = nil
        heldStatus = nil
        text = ""
        answerHeight = 0
    }

    func hasDraft(_ id: UUID) -> Bool { id == openId ? Self.isMeaningful(text) : drafts[id] != nil }

    static func isMeaningful(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

extension AppStore {
    /// Si a esta sesión se le puede contestar desde el Inicio.
    func replyGate(_ id: UUID) -> ReplyGate {
        guard let rt = runtimes[id], !rt.isStopping, !rt.isSwitchingAgent else { return .closed }
        return ReplyGate(status: rt.status, running: rt.kind.isAgent && rt.isRunning,
                         tellsPermission: rt.kind.reportsConversation && (rt.hooksSeen || rt.turnSignal != nil),
                         hasUnsentText: rt.draft.hasText)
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

    /// Despliega la tarjeta con la respuesta entera: leerla ahí cuenta como haberla visto.
    func openHomeReply(_ id: UUID) {
        homeReplies.open(id, status: runtimes[id]?.status)
        if let rt = runtimes[id], rt.status != .attention { markSeen(rt) }
    }
}
