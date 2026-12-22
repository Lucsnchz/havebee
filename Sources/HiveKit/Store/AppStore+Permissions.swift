import Foundation
import HiveCore

/// Un permiso de Claude que se puede contestar desde el Inicio: su hook sigue esperando.
struct PermissionOffer: Identifiable, Equatable {
    let id: UUID
    let details: PermissionDetails
    let key: PermissionRequestKey
    /// Lo que dice la tarjeta de una sesión que pide permiso.
    let notice: String
    /// Desde acá el hook ya no espera.
    let expires: Date
    /// Ya llegó también el aviso de este pedido. Cuando la sesión vuelve a trabajar, uno que todavía no llegó
    /// es de después.
    var isAnnounced: Bool
    /// Lo que contestaste, hasta que el hook confirme que lo recibió.
    var answer: Bool?
}

/// Por qué un pedido ya no se puede contestar desde el Inicio.
struct PermissionNote: Equatable {
    enum Reason: String {
        case seen = "Ya lo viste en la terminal: contestalo ahí."
        case tooLong = "Es muy largo para leerlo acá: contestalo en la terminal."
        case expired = "Pasaron 10 minutos: contestalo en la terminal."
        case gone = "Claude ya no espera la respuesta desde acá: mirá la terminal."
        case notDelivered = "Tu respuesta no le llegó: contestalo en la terminal."
    }

    let key: PermissionRequestKey
    let reason: Reason
}

/// Contestar permisos de Claude desde el Inicio. Apagado (como viene) no se escucha nada.
extension AppStore {
    /// Escucha o deja de escuchar según Ajustes. Apagarlo suelta a los que esperan.
    func syncPermissionDesk() {
        guard !isShuttingDown, environment.settings().answersPermissions else {
            permissionDeskFailed = false
            guard let desk = permissionDesk else { return }
            permissionDesk = nil
            desk.stop()
            for rt in runtimes.values where !rt.permissionOffers.isEmpty { rt.permissionOffers = [] }
            return
        }
        guard permissionDesk == nil, !permissionDeskFailed else { return }
        let desk = PermissionDesk(folder: environment.paths.permissionsDir)
        permissionDesk = desk
        do {
            try desk.start { [weak self, weak desk] event in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, let desk, self.permissionDesk === desk else { return }
                        switch event {
                        case .asked(let ask): self.permissionAsked(ask, at: desk)
                        case .ended(let id, let delivered): self.permissionEnded(id, delivered: delivered)
                        }
                    }
                }
            }
        } catch {
            permissionDesk = nil
            permissionDeskFailed = true
            showNotice("No pude preparar los permisos desde el Inicio: se contestan en la terminal.")
        }
    }

    private func permissionAsked(_ ask: PermissionAsk, at desk: PermissionDesk) {
        guard environment.settings().answersPermissions, let rt = runtimes[ask.sessionId], rt.kind == .claude, rt.isRunning,
              rt.launchId == ask.launchId, !rt.isStopping, !rt.isSwitchingAgent, !rt.status.isStopping,
              let ctx = sessionContext(ask.sessionId),
              let details = PermissionDetails(payload: ask.payload, directory: ctx.project.directory(for: ctx.branch)) else {
            desk.dismiss(ask.id)
            return
        }
        let key = PermissionRequestKey(payload: ask.payload)
        guard details.fits, !isOnScreen(ask.sessionId) else {
            desk.dismiss(ask.id)
            rt.permissionNote = PermissionNote(key: key, reason: details.fits ? .seen : .tooLong)
            return
        }
        let notice = AgentEventInterpreter.permissionText(toolName: key.toolName, input: key.input, cwd: ask.payload["cwd"]?.string)
        rt.permissionOffers.append(PermissionOffer(
            id: ask.id, details: details, key: key, notice: notice,
            expires: environment.now().addingTimeInterval(TimeInterval(PermissionBridge.answerTimeout - 5)),
            isAnnounced: rt.status == .attention && rt.pendingPermission == key))
        desk.hold(ask.id)
    }

    /// «Permitir una vez» o «Rechazar». Vale solo para ese pedido, y solo si todavía espera.
    func answerPermission(_ id: UUID, of sessionId: UUID, allow: Bool) {
        guard let rt = runtimes[sessionId], let index = rt.permissionOffers.firstIndex(where: { $0.id == id }), let desk = permissionDesk,
              environment.settings().answersPermissions, rt.status == .attention, rt.isRunning,
              environment.now() < rt.permissionOffers[index].expires else {
            showNotice("Ese pedido ya no espera una respuesta: no se mandó nada.")
            return
        }
        guard rt.permissionOffers[index].answer == nil else { return }
        rt.permissionOffers[index].answer = allow
        desk.answer(id, allow: allow)
    }

    /// El hook terminó: recibió tu respuesta, o Claude dejó de esperarlo.
    private func permissionEnded(_ id: UUID, delivered: Bool) {
        guard let rt = runtimes.values.first(where: { $0.permissionOffers.contains { $0.id == id } }),
              let index = rt.permissionOffers.firstIndex(where: { $0.id == id }) else { return }
        let offer = rt.permissionOffers.remove(at: index)
        guard delivered else {
            let reason: PermissionNote.Reason = offer.answer != nil ? .notDelivered : environment.now() >= offer.expires ? .expired : .gone
            rt.permissionNote = PermissionNote(key: offer.key, reason: reason)
            return
        }
        markSeen(rt)
        let now = environment.now()
        projects.updateSession(rt.sessionId) { $0.lastActivityAt = now }
        scheduleSave()
        // Si después pidió otra cosa, sigue frenada por esa.
        guard rt.status == .attention, rt.pendingPermission == nil || rt.pendingPermission == offer.key else { return }
        if let next = rt.permissionOffers.first {
            rt.pendingPermission = next.key
            rt.statusNotice = next.notice
        } else {
            // Como el Enter en la terminal: sus hooks confirman lo que hace después.
            rt.manuallyInterrupted = false
            setStatus(rt, .working, recordWork: false)
        }
    }

    /// Suelta pedidos sin contestarlos: siguen en la terminal, como siempre.
    func withdrawPermissions(_ rt: SessionRuntime, _ reason: PermissionNote.Reason, where isGone: (PermissionOffer) -> Bool = { _ in true }) {
        for offer in rt.permissionOffers where isGone(offer) {
            permissionDesk?.dismiss(offer.id)
            rt.permissionNote = PermissionNote(key: offer.key, reason: reason)
        }
        if rt.permissionOffers.contains(where: isGone) { rt.permissionOffers.removeAll(where: isGone) }
    }

    /// Lo que un aviso de Claude dice de los pedidos que esperan: cuál llegó y cuál ya se resolvió.
    func trackPermissions(_ event: HiveEvent, in rt: SessionRuntime) {
        guard !rt.permissionOffers.isEmpty else { return }
        let key = PermissionRequestKey(payload: event.payload)
        switch event.name {
        case "PermissionRequest":
            for index in rt.permissionOffers.indices where rt.permissionOffers[index].key == key { rt.permissionOffers[index].isAnnounced = true }
        case "PostToolUse", "PostToolUseFailure":
            withdrawPermissions(rt, .gone) { $0.key.agentId == key.agentId && $0.key.matches(event.payload) }
        case "PostToolBatch":
            withdrawPermissions(rt, .gone) { $0.key.isResolved(byBatch: event.payload) }
        default: break
        }
    }
}
