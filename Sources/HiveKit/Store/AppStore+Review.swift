import Foundation
import HiveCore

/// La otra IA que revisa cuando una termina un pedido y cambió archivos (ver `Review`). Se prende por proyecto.
extension AppStore {
    func setReviews(_ on: Bool, project id: UUID) {
        projects.updateProject(id) { $0.reviews = on }
        scheduleSave()
        guard !on, let project = project(id) else { return }
        // Lo que estaba en marcha tampoco se revisa. Si ya se le mandó lo que encontró, termina con eso.
        for id in project.allSessions.map(\.id) where reviewMarks[id] != nil || (isUnderReview(id) && reviews[id]?.phase != .fixing) {
            let notice = reviewNotices[id]
            forgetReview(id)
            reviewNotices[id] = notice
            announceReview(id, nil)
        }
    }

    /// Quién revisa lo que hace `kind`: Codex a Claude y a Grok, Claude a Codex.
    func reviewer(of kind: SessionKind) -> SessionKind? {
        guard kind.reportsConversation else { return nil }
        return [SessionKind.codex, .claude].first { other in
            other != kind && other.binary.map { environment.processes.resolve($0, path: currentPATH) != nil } == true
        }
    }

    // MARK: - Cuándo empieza un pedido

    /// Empezó un pedido tuyo: se anota cómo estaban los archivos. Si no termina y seguís escribiendo, es el mismo.
    func requestBegan(_ rt: SessionRuntime) {
        let id = rt.sessionId
        // Lo que recibe es la revisión: lo que corrija no se vuelve a revisar.
        if let review = reviews[id], review.isDelivering || (review.phase == .fixing && rt.kind == .codex) { return }
        guard reviewMarks[id] == nil, let ctx = sessionContext(id) else { return }
        let mark = openReviewMarks.removeValue(forKey: id)
        if let review = reviews.removeValue(forKey: id), review.isActive {
            reviewNotices[id] = nil
            if let reader = review.readerId { retire(reader) }
            // Le pediste otra cosa antes de que terminen de revisarla: se revisa todo junto al final.
            if review.phase != .fixing, let mark {
                reviewMarks[id] = mark
                return
            }
        }
        guard ctx.project.reviews, !ctx.project.isScratch, ctx.session.start?.secondOpinionOf == nil, reviewer(of: rt.kind) != nil,
              // En una carrera cada una ya compite con la otra.
              !races.contains(where: { $0.entries.contains { $0.sessionId == id } }) else { return }
        let git = self.git, folder = ctx.project.directory(for: ctx.branch)
        reviewMarks[id] = Task.detached(priority: .userInitiated) { git.mark(in: folder) }
    }

    // MARK: - Un paso

    func tickReviews(now: Date) {
        for id in Array(reviewMarks.keys) {
            guard let rt = runtimes[id], rt.isRunning, let ctx = sessionContext(id), !ctx.session.isArchived else {
                forgetReview(id)
                continue
            }
            // Si lo cortaste o se quedó quieto no terminó: se revisa cuando termine, con lo que le pidas después.
            guard rt.status == .waiting, rt.turnEndedAt != nil, rt.backgroundAgents == 0, rt.heldTurn == nil, !rt.isStopping,
                  ctx.session.start?.promptSent != true, let mark = reviewMarks.removeValue(forKey: id) else { continue }
            beginReview(of: ctx, mark: mark, now: now)
        }
        for (id, review) in reviews where review.isActive && review.phase != .checking {
            guard sessionContext(id)?.session.isArchived == false else {
                forgetReview(id)
                continue
            }
            var next = review
            let order = next.step(now: now, reader: readerSight(review.readerId), author: authorSight(id), isAlone: isOvernight(id))
            if next != review { reviews[id] = next }
            if let order { carryOut(order, for: id) }
        }
    }

    /// Que no se sepa todavía si hay que revisarla, o que la estén revisando.
    func isUnderReview(_ id: UUID) -> Bool {
        reviews[id]?.isActive == true || (reviewMarks[id] != nil && runtimes[id]?.turnEndedAt != nil)
    }

    private func isOvernight(_ id: UUID) -> Bool { night.errands.contains { $0.sessionId == id && (night.isOn || !$0.isOver) } }

    private func beginReview(of ctx: (project: Project, branch: Branch, session: Session), mark: Task<FolderMark?, Never>, now: Date) {
        let id = ctx.session.id, git = self.git, folder = ctx.project.directory(for: ctx.branch)
        guard let kind = reviewer(of: ctx.session.kind) else { return announceReview(id, nil) }
        reviews[id] = Review(reviewer: kind)
        openReviewMarks[id] = mark
        Task {
            let commit = await mark.value?.commit
            let files = await Task.detached(priority: .userInitiated) { () -> [String] in
                guard let mark = await mark.value else { return [] }
                return git.changes(since: mark, in: folder)?.map(\.path) ?? []
            }.value
            guard reviews[id]?.phase == .checking else { return }
            guard let commit, !files.isEmpty else {
                reviews[id] = nil
                openReviewMarks[id] = nil
                return announceReview(id, nil)
            }
            let budget = nightBudget(kind, now: environment.now())
            if budget.blockedUntil != nil || (isOvernight(id) && (budget.weekly ?? 0) >= Double(night.settings.weeklyCap)) {
                return endReview(id, note: String(localized: "llegó a su límite de uso"))
            }
            openReader(kind, on: ctx, commit: commit, files: files)
        }
    }

    private func openReader(_ kind: SessionKind, on ctx: (project: Project, branch: Branch, session: Session), commit: String, files: [String]) {
        let id = ctx.session.id
        // Queda una pestaña de revisión por sesión, la última.
        for old in ctx.project.allSessions where old.start?.isReview == true && old.start?.secondOpinionOf == id && !old.isArchived { retire(old.id, archive: true) }
        var start = SessionStart(prompt: ReviewText.request(on: ctx.session.kind, commit: commit, files: files), permissions: .readOnly, secondOpinionOf: id)
        start.isReview = true
        guard let session = addSession(to: ctx.branch.id, kind: kind, start: start) else {
            return endReview(id, note: String(localized: "no se pudo abrir su sesión"))
        }
        projects.updateSession(session.id) { $0.name = String(localized: "Revisión: \(ctx.session.name)") }
        reviews[id]?.opened(session.id, now: environment.now())
        saveNow()
        launch(session.id) { [weak self] result in
            guard result != .started else { return }
            self?.endReview(id, note: String(localized: "no se pudo abrir su sesión"))
        }
    }

    // MARK: - Lo que se ve

    private func readerSight(_ id: UUID?) -> Review.Reader {
        guard let id, let session = sessionContext(id)?.session, !session.isArchived, let rt = runtimes[id] else { return .gone(String(localized: "se cerró su sesión")) }
        guard !rt.isLaunching, !awaitingGuardian.contains(id) else { return .unknown }
        switch rt.status {
        case .idle, .working, .stopping: return .unknown
        case .attention: return .stuck(rt.notice ?? String(localized: "pide permiso"))
        case .paused: return .gone(String(localized: "llegó a su límite de uso"))
        case .failed: return .gone(rt.notice ?? rt.status.label(for: rt.kind))
        case .waiting:
            if session.start?.promptSent == true { return .stuck(Self.startStalledNotice) }
            guard rt.turnEndedAt != nil else { return rt.wasInterrupted ? .gone(String(localized: "la frenaste")) : .unknown }
            return lastAnswer(of: id).map { .answered($0) } ?? .unknown
        case .crashed, .exited, .dormant: return .gone(String(localized: "se cerró su sesión"))
        }
    }

    private func authorSight(_ id: UUID) -> Review.Author {
        guard let rt = runtimes[id], rt.isRunning, !rt.isStopping else { return .closed }
        switch rt.status {
        case .working: return .working
        // Se cortó, o la frenaste: no va a seguir con esto.
        case .failed: return .closed
        case .waiting:
            guard rt.turnEndedAt != nil else { return rt.wasInterrupted ? .closed : .busy }
            if question(from: id) != nil { return .asking }
            return replyGate(id) == .open ? .free : .writing
        default: return .busy
        }
    }

    private func lastAnswer(of id: UUID) -> String? { history.load(id).last { $0.role == .assistant }?.text }

    // MARK: - Cumplir

    private func carryOut(_ order: Review.Order, for id: UUID) {
        switch order {
        case .ended(let result): finishReview(id, result)
        case .send(let text):
            Task {
                guard await ReplySender.deliver(text, to: id, store: self) != .sent else { return }
                reviews[id]?.notDelivered()
                if let result = reviews[id]?.result { finishReview(id, result) }
            }
        }
    }

    private func endReview(_ id: UUID, note: String) {
        guard let review = reviews[id], review.isActive else { return }
        _ = reviews[id]?.end(.init(.failed, by: review.reviewer, note: note))
        if let result = reviews[id]?.result { finishReview(id, result) }
    }

    private func finishReview(_ id: UUID, _ result: ReviewResult) {
        openReviewMarks[id] = nil
        noteReview(result, of: id)
        if let reader = reviews[id]?.readerId {
            if let rt = runtimes[reader] { markSeen(rt) }
            // Lo que queda para vos se lee en su pestaña; lo demás ya no la necesita abierta, y si tardó de más no sigue gastando.
            if result.ending != .yours { retire(reader) }
        }
        announceReview(id, result)
    }

    /// El aviso de que terminó esperaba a la revisión: va uno solo, con lo que salió.
    private func announceReview(_ id: UUID, _ result: ReviewResult?) {
        guard let body = reviewNotices.removeValue(forKey: id), let rt = runtimes[id], rt.status == .waiting, rt.unseen, !isOnScreen(id) else { return }
        postNotification(id, body: [result?.text, body].compactMap(\.self).joined(separator: "\n"), status: .waiting)
    }

    /// Si el aviso de que terminó tiene que esperar. Una pregunta no espera.
    func holdsNotice(_ id: UUID, status: SessionStatus, body: String) -> Bool {
        guard status == .waiting, isUnderReview(id), question(from: id) == nil else { return false }
        reviewNotices[id] = body
        return true
    }

    /// Cierra la sesión que revisó, salvo que la estés mirando o le hayas escrito.
    private func retire(_ id: UUID, archive: Bool = false) {
        guard let session = sessionContext(id)?.session, !session.isArchived, !isOnScreen(id), selection != .session(id),
              runtimes[id].map({ !$0.wroteHere && !$0.draft.hasAnyLetter }) ?? true,
              history.load(id).count(where: { $0.role == .user }) <= 1 else { return }
        if archive {
            stopArchived(id)
            projects.updateSession(id) { $0.archivedAt = environment.now() }
            scheduleSave()
        } else {
            stop(id)
        }
    }

    private func forgetReview(_ id: UUID) {
        reviewMarks[id] = nil
        openReviewMarks[id] = nil
        reviewNotices[id] = nil
        if let review = reviews.removeValue(forKey: id), review.isActive, let reader = review.readerId { retire(reader) }
    }

    // MARK: - Lo que hacés vos

    /// Encontró algo y no se mandó solo: se lo mandás vos después de leerlo.
    func sendReview(_ id: UUID) {
        guard authorSight(id) == .free || authorSight(id) == .asking, let answer = reviews[id]?.readerId.flatMap(lastAnswer),
              let order = reviews[id]?.sendAnyway(answer, now: environment.now()) else {
            return showNotice(String(localized: "Ahora no se le puede escribir: fijate qué está haciendo"))
        }
        carryOut(order, for: id)
    }

    func dismissReview(_ id: UUID) {
        guard reviews[id]?.isActive == false else { return }
        reviews[id] = nil
    }
}

extension ReviewResult {
    /// Lo que dice la tarjeta.
    var text: String {
        let name = reviewer.label
        switch ending {
        case .clean: return String(localized: "\(name) revisó y no encontró nada")
        case .handled:
            guard let found else { return String(localized: "\(name) revisó y ya se atendió lo que encontró") }
            return found == 1 ? String(localized: "\(name) encontró 1 cosa, ya atendida") : String(localized: "\(name) encontró \(found) cosas, ya atendidas")
        case .yours:
            guard let found else { return String(localized: "\(name) revisó: fijate qué dice") }
            return found == 1 ? String(localized: "\(name) encontró 1 cosa: fijate vos") : String(localized: "\(name) encontró \(found) cosas: fijate vos")
        case .failed: return note.map { String(localized: "\(name) no pudo revisar: \($0)") } ?? String(localized: "\(name) no pudo revisar")
        }
    }
}

extension Review {
    /// Cómo va, para la tarjeta. Mientras se mira si hay algo que revisar, nada.
    var text: String? {
        switch phase {
        case .checking: nil
        case .reading: String(localized: "\(reviewer.label) está revisando lo que hizo")
        case .fixing: String(localized: "Viendo lo que encontró \(reviewer.label)")
        case .over(let result): result.text
        }
    }
}
