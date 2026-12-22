import HiveCore
import SwiftUI

/// La franja de la izquierda de cada línea del diff, con sus números: ahí se eligen las líneas para comentar. El
/// texto queda afuera, para poder seleccionarlo y copiarlo.
struct DiffLineGutter: View {
    nonisolated static let space = "diff"
    let line: DiffLine
    let showsPlus: Bool
    /// `extends`: con ⇧, se suma a lo que ya elegiste.
    let pick: (_ from: Int, _ y: CGFloat?, _ extends: Bool) -> Void
    let finish: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Image(systemName: "plus.bubble.fill")
                .font(HiveFont.meta)
                .foregroundStyle(Theme.accent)
                .opacity(showsPlus ? 1 : 0)
                .frame(width: 24, height: 15)
            number(line.oldNumber)
            number(line.newNumber)
        }
        .contentShape(Rectangle())
        .textSelection(.disabled)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)).modifiers(.shift)
            .onChanged { pick(line.id, $0.location.y, true) }
            .onEnded { _ in finish() }
            .exclusively(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                .onChanged { pick(line.id, $0.location.y, false) }
                .onEnded { _ in finish() }))
        .help("Comentar esta línea. Arrastrá para elegir varias, o ⇧clic para llegar hasta acá.")
        .accessibilityElement()
        .accessibilityLabel("Comentar \(DiffComment.place([line]))")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            pick(line.id, nil, false)
            finish()
        }
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "")
            .frame(width: 40, alignment: .trailing)
            .foregroundStyle(Theme.secondaryText)
    }
}

/// Dónde está cada línea a la vista, para saber sobre cuál pasa el mouse al arrastrar. No es estado: cambia al
/// desplazarte y nadie se dibuja con esto.
@MainActor
final class DiffLineFrames {
    private var frames: [Int: ClosedRange<CGFloat>] = [:]

    subscript(id: Int) -> ClosedRange<CGFloat>? {
        get { frames[id] }
        set { frames[id] = newValue }
    }

    /// La línea a esa altura, o la más cercana si caíste entre dos (un comentario ocupa lugar en el medio).
    func line(at y: CGFloat) -> Int? {
        frames.min { distance($0.value, y) < distance($1.value, y) }?.key
    }

    private func distance(_ frame: ClosedRange<CGFloat>, _ y: CGFloat) -> CGFloat {
        max(frame.lowerBound - y, y - frame.upperBound, 0)
    }
}

/// Donde se escribe un comentario, debajo de las líneas elegidas.
struct DiffCommentComposer: View {
    let review: DiffReview
    let draft: DiffReview.Draft

    var body: some View {
        @Bindable var review = review
        VStack(alignment: .leading, spacing: 8) {
            Text(DiffComment.place(draft.lines).capitalizedFirst)
                .font(HiveFont.meta.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
            ZStack(alignment: .topLeading) {
                MCPPlainTextEditor(text: $review.note, font: .systemFont(ofSize: HiveFont.Size.body), label: String(localized: "Comentario, \(DiffComment.place(draft.lines))"),
                                   takesFocus: true)
                if review.note.isEmpty {
                    Text("Qué hay que cambiar o explicar")
                        .font(HiveFont.body)
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: 66)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
            HStack(spacing: 8) {
                Spacer()
                Button("Cancelar") { review.cancelDraft() }
                    .help("Cerrar sin guardar lo que escribiste acá")
                Button(review.comments.contains { $0.id == draft.id } ? "Guardar" : "Agregar comentario") { review.saveDraft() }
                    .buttonStyle(.hiveProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(review.hasBlankDraft)
                    .help("Sumarlo a los que vas a mandar (⌘↩)")
            }
            .controlSize(.small)
        }
        .modifier(DiffCommentBox())
        // Al pasar a otras líneas es otro comentario: el campo arranca de cero y toma el teclado.
        .id(draft.id)
    }
}

/// Un comentario ya escrito.
struct DiffCommentCard: View {
    let comment: DiffComment
    /// Con el archivo, en la lista de todos.
    var showsPath = false
    /// Las líneas como las viste, cuando no se ven al lado.
    var showsCode = false
    /// El diff cambió y esas líneas ya no están así.
    var isOutdated = false
    let edit: (() -> Void)?
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(showsPath ? "\((comment.path as NSString).lastPathComponent), \(comment.fullPlace)" : comment.place.capitalizedFirst)
                    .font(HiveFont.meta.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(comment.path)
                Spacer(minLength: 8)
                if let edit {
                    Button("Editar", action: edit).help("Cambiar este comentario")
                }
                Button("Borrar", action: remove).help("Borrar este comentario")
            }
            .controlSize(.small)
            if isOutdated {
                Text("El diff cambió desde que comentaste estas líneas. Así las viste:")
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.secondaryText)
            }
            if showsCode {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(comment.lines.prefix(Self.codeLines)) { line in
                        Text(line.text.isEmpty ? " " : line.text)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(DiffLineColors.background(line.kind))
                    }
                    if comment.lines.count > Self.codeLines {
                        Text("… \(comment.lines.count - Self.codeLines) más").foregroundStyle(Theme.secondaryText).padding(.horizontal, 6)
                    }
                }
                .font(HiveFont.mono)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            Text(comment.note.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(HiveFont.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .modifier(DiffCommentBox())
    }

    private static let codeLines = 5
}

private struct DiffCommentBox: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(10)
            .frame(maxWidth: 620, alignment: .leading)
            .background(Theme.accentFill.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.accent.opacity(0.4)))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// La barra de abajo de la hoja: cuántos comentarios juntaste, a qué sesión van y el botón para mandarlos.
struct DiffCommentBar: View {
    @Environment(AppStore.self) private var store
    let directory: String
    let review: DiffReview
    /// Tocaste cerrar con comentarios sin mandar.
    @Binding var isClosing: Bool
    /// Muestra el archivo de un comentario. Nil si ya no está entre los cambios.
    let open: (DiffComment) -> (() -> Void)?
    let dismiss: () -> Void
    @State private var isSending = false
    /// La sesión que en el último intento todavía no había avisado que arrancó.
    @State private var notReady: (session: UUID, obstacle: ReplySender.Obstacle)?
    @State private var showsAll = false
    @State private var copied = false

    /// A quién van. Nil si la elegida ya no está en la lista: no se cambia por otra sin que lo decidas.
    private var recipient: Session? { store.diffRecipients(in: directory).first { $0.id == review.recipient } }

    var body: some View {
        let comments = review.all
        let recipients = store.diffRecipients(in: directory)
        VStack(alignment: .leading, spacing: 8) {
            if comments.isEmpty {
                Text("Para comentarle algo a la IA, tocá el número de una línea o arrastrá sobre varias.")
                    .foregroundStyle(Theme.secondaryText)
            } else if isClosing {
                question(comments)
            } else {
                if let recipient {
                    if let warning = warning(recipient) { notice(warning) }
                } else if !recipients.isEmpty {
                    notice(Warning(text: String(localized: "\(chosenName) ya no trabaja en esta carpeta. Elegí a quién mandarlos.")))
                } else {
                    Text("No hay ninguna sesión de Claude, Codex o Grok en esta carpeta. Podés copiar los comentarios, o cerrar y guardarlos para después.")
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                controls(comments, recipients: recipients)
            }
        }
        .font(HiveFont.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(isSending)
        .onAppear { review.recipient = recipients.first?.id }
        .onChange(of: recipients.first?.id) { _, first in if review.recipient == nil { review.recipient = first } }
        // Si borraste el último, no queda nada que preguntar.
        .onChange(of: comments.isEmpty) { _, isEmpty in if isEmpty { isClosing = false } }
    }

    private func controls(_ comments: [DiffComment], recipients: [Session]) -> some View {
        @Bindable var review = review
        return HStack(spacing: 8) {
            Button(Self.summary(comments)) { showsAll = true }
                .help("Ver todos los comentarios")
                .popover(isPresented: $showsAll, arrowEdge: .top) { list(comments) }
            Spacer(minLength: 8)
            if !recipients.isEmpty {
                Picker("Para", selection: $review.recipient) {
                    if recipient == nil { Text("Elegí una sesión").tag(review.recipient) }
                    ForEach(recipients) { Text(Self.title($0)).tag(Optional($0.id)) }
                }
                .frame(maxWidth: 280)
                .fixedSize(horizontal: false, vertical: true)
                .help("A qué sesión se le mandan")
            }
            Button(copied ? "Copiado" : "Copiar") { copy(comments) }
                .help("Copiar los comentarios, con su archivo, línea y código")
            Button(isSending ? "Mandando…" : comments.count == 1 ? "Mandar comentario" : "Mandar \(comments.count) comentarios") { send() }
                .buttonStyle(.hiveProminent)
                // Mientras escribís uno, ⌘↩ lo agrega.
                .keyboardShortcut(review.draft == nil ? KeyboardShortcut(.return, modifiers: .command) : nil)
                .disabled(recipient.map { ReplySender.obstacle(to: $0.id, store: store) != nil } ?? true)
                .help(review.draft == nil ? "Van todos juntos, en un solo mensaje (⌘↩)" : "Van todos juntos, en un solo mensaje")
        }
    }

    private func question(_ comments: [DiffComment]) -> some View {
        HStack(spacing: 8) {
            Text(comments.count == 1 ? "Tenés un comentario sin mandar." : "Tenés \(comments.count) comentarios sin mandar.")
                .font(HiveFont.heading)
            Spacer(minLength: 8)
            Button(comments.count == 1 ? "Descartarlo" : "Descartarlos", role: .destructive) {
                review.remove(Set(comments.map(\.id)))
                dismiss()
            }
            .foregroundStyle(Theme.danger)
            .help("Cerrar y perder lo que escribiste")
            Button("Guardar para después", action: saveAndDismiss)
                .help("Cerrar. Vuelven a estar cuando abras un diff de esta carpeta.")
            Button("Quedarme acá") { isClosing = false }
                .buttonStyle(.hiveProminent)
                .help("No cerrar")
        }
    }

    private func list(_ comments: [DiffComment]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(comments) { comment in
                    DiffCommentCard(comment: comment, showsPath: true, showsCode: true, edit: open(comment).map { open in
                        {
                            showsAll = false
                            open()
                            review.edit(comment.id)
                        }
                    }) { review.remove([comment.id]) }
                }
            }
            .padding(.vertical, 6)
        }
        .frame(width: 460)
        .frame(maxHeight: 420)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Por qué no se puede mandar

    private struct Warning {
        var text: String
        var action: (title: String, help: String, run: () -> Void)?
        var offersSending = false
    }

    private func warning(_ session: Session) -> Warning? {
        let name = NameList.quoted(session.name)
        let goThere = (String(localized: "Ir a la sesión"), String(localized: "Guardar los comentarios, cerrar el diff y abrir la sesión"), { saveAndDismiss(); HiveNavigator.reveal(store, session: session.id) })
        let obstacle = ReplySender.obstacle(to: session.id, store: store)
        let hasDraft = store.runtimes[session.id]?.draft.hasText == true
        // Primero esto: con un permiso pendiente, «después mandá los comentarios» haría que lleguen dos veces.
        if let written = review.written, written.session == session.id, obstacle != .closed {
            return Warning(text: Self.writtenText(in: name, obstacle: obstacle, isThere: hasDraft),
                           action: hasDraft ? goThere : (String(localized: "Borrarlos"), String(localized: "Sacar esos comentarios de acá"), { review.remove(written.comments) }))
        }
        switch obstacle {
        case .permission: return Warning(text: String(localized: "\(name) está pidiendo permiso. Contestale primero y después mandá los comentarios."), action: goThere)
        case .limit: return Warning(text: String(localized: "\(name) está en pausa por el límite de uso. Mandalos cuando se libere."), action: goThere)
        case .closed, .missing:
            if store.runtimes[session.id]?.status.isStopping == true { return Warning(text: String(localized: "\(name) se está cerrando.")) }
            return Warning(text: String(localized: "\(name) está cerrada."), action: (String(localized: "Abrirla"), String(localized: "Abrir la sesión de fondo, sin salir del diff"), { launch(session.id) }))
        case .starting, .silent, nil: break
        }
        if let notReady, notReady.session == session.id {
            guard notReady.obstacle == .silent else { return Warning(text: String(localized: "\(name) todavía está arrancando. Probá de nuevo en unos segundos.")) }
            return Warning(text: String(localized: "\(name) no avisó que arrancó. Fijate si está preguntando algo: mandarlos podría contestarlo."),
                           action: goThere, offersSending: true)
        }
        if hasDraft {
            return Warning(text: String(localized: "\(name) tiene algo escrito sin mandar: va a ir junto con los comentarios."), action: goThere)
        }
        return nil
    }

    /// `isThere`: el texto sigue en la sesión. Si no, lo mandaste o lo borraste desde ahí.
    static func writtenText(in name: String, obstacle: ReplySender.Obstacle?, isThere: Bool) -> String {
        guard isThere else { return String(localized: "Los comentarios ya quedaron escritos en \(name) la vez anterior. Si los mandaste desde ahí, borralos.") }
        return switch obstacle {
        case .permission: String(localized: "Los comentarios ya quedaron escritos en \(name), sin mandar, y ahora pide permiso. Contestale y mandalos desde ahí.")
        case .limit: String(localized: "Los comentarios ya quedaron escritos en \(name), sin mandar, y está en pausa por el límite de uso. Mandalos desde ahí cuando se libere.")
        default: String(localized: "Los comentarios ya quedaron escritos en \(name), sin mandar. Mandalos desde ahí: si los mandás de nuevo, llegan dos veces.")
        }
    }

    private var chosenName: String {
        review.recipient.flatMap { store.sessionContext($0)?.session.name }.map(NameList.quoted) ?? String(localized: "La sesión que elegiste")
    }

    private func notice(_ warning: Warning) -> some View {
        HStack(spacing: 8) {
            Label(warning.text, systemImage: "exclamationmark.circle")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let action = warning.action { Button(action.title, action: action.run).help(action.help) }
            if warning.offersSending {
                Button("Mandar igual") { send(evenIfSilent: true) }
                    .help("Mandarlos sin esperar a que avise")
            }
        }
    }

    // MARK: - Acciones

    /// Busca a quién van recién acá: SwiftUI puede quedarse con la primera versión de la acción de un atajo, y ⌘↩
    /// mandaría a la sesión que estaba elegida antes.
    private func send(evenIfSilent: Bool = false) {
        guard let session = recipient else { return }
        review.saveDraft()
        let comments = review.comments
        isSending = true
        notReady = nil
        Task {
            let delivery = await ReplySender.deliver(DiffCommentMessage.text(comments), to: session.id, store: store, evenIfSilent: evenIfSilent)
            isSending = false
            switch delivery {
            case .sent:
                review.remove(Set(comments.map(\.id)))
                store.showNotice(comments.count == 1 ? String(localized: "Le mandé el comentario a «\(session.name)»") : String(localized: "Le mandé \(comments.count) comentarios a «\(session.name)»"))
                dismiss()
            case .unsubmitted(.permission), .unsubmitted(.limit): review.markWritten(in: session.id)
            case .blocked(let obstacle) where obstacle == .starting || obstacle == .silent: notReady = (session.id, obstacle)
            case .blocked, .unsubmitted: break // Ya lo dice el aviso de la sesión.
            }
        }
    }

    private func launch(_ id: UUID) {
        if store.runtimes[id]?.status == .dormant { store.activate(id) } else { store.relaunch(id) }
    }

    private func saveAndDismiss() {
        review.saveDraft()
        store.showNotice(review.comments.count == 1 ? String(localized: "Guardé el comentario: vas a encontrarlo al abrir un diff de esta carpeta")
                         : String(localized: "Guardé los comentarios: vas a encontrarlos al abrir un diff de esta carpeta"))
        dismiss()
    }

    private func copy(_ comments: [DiffComment]) {
        ExternalApps.copyToPasteboard(DiffCommentMessage.text(comments))
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    // MARK: - Textos

    /// «3 comentarios en 2 archivos»
    static func summary(_ comments: [DiffComment]) -> String {
        let files = Set(comments.map(\.path)).count
        let count = comments.count == 1 ? String(localized: "1 comentario") : String(localized: "\(comments.count) comentarios")
        return files == 1 ? count : String(localized: "\(count) en \(files) archivos")
    }

    /// El nombre de la sesión y, si no lo dice, qué IA es.
    static func title(_ session: Session) -> String {
        let kind = session.kind.defaultName
        return session.name.hasPrefix(kind) ? session.name : "\(session.name) (\(kind))"
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
