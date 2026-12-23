import AppKit
import HiveCore
import SwiftUI

/// Visor de diffs: archivos modificados a la izquierda, el diff del elegido a la derecha.
struct DiffSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let target: DiffTarget
    @State private var selected: Int
    @State private var diff: FileDiff?
    /// Conflictos que resolviste en esta hoja (ruta → cómo), para no volver a ofrecerlo.
    @State private var resolved: [String: String] = [:]
    @State private var resolving = false
    /// Error al resolver: se muestra en la barra, porque una alerta no aparece encima de esta hoja.
    @State private var resolveError: String?
    /// Lo que tocaste en la barra de conflicto y espera tu confirmación (pisar un archivo no se deshace).
    @State private var pendingChoice: ConflictChoice?
    @State private var copied = false
    /// Las líneas que estás eligiendo con el mouse para comentar, por su `id`.
    @State private var picking: (from: Int, to: Int)?
    @State private var frames = DiffLineFrames()
    /// Quisiste cerrar con comentarios sin mandar: la barra de abajo pregunta qué hacer.
    @State private var isClosing = false

    private var review: DiffReview { store.diffReview(for: target.directory) }

    /// `pendingChoice`: para mostrar la confirmación ya abierta (las capturas de los tests).
    init(target: DiffTarget, pendingChoice: ConflictChoice? = nil) {
        self.target = target
        _selected = State(initialValue: target.selected)
        _pendingChoice = State(initialValue: pendingChoice)
    }

    var body: some View {
        let file = target.files.indices.contains(selected) ? target.files[selected] : nil
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                fileList
                    .frame(width: 260)
                    .background(Color.primary.opacity(0.03))
                Divider()
                VStack(spacing: 0) {
                    if let file { header(file) }
                    Divider()
                    content
                }
            }
            Divider()
            DiffCommentBar(directory: target.directory, review: review, isClosing: $isClosing, open: opener(for:), dismiss: { dismiss() })
        }
        .frame(minWidth: 800, idealWidth: 1060, maxWidth: .infinity, minHeight: 500, idealHeight: 680, maxHeight: .infinity)
        .task(id: selected) {
            resolveError = nil
            await load()
        }
        .onChange(of: selected) {
            pendingChoice = nil
            // El que estabas escribiendo es del archivo anterior (salvo que lo hayas abierto desde la lista).
            if let draft = review.draft, !isShown(draft.path, staged: draft.staged) { review.saveDraft() }
        }
        .background {
            // Flechas para pasar de archivo, Esc para cerrar.
            Group {
                // Mientras escribís un comentario, las flechas mueven el cursor.
                Group {
                    Button("") { move(-1) }.keyboardShortcut(.upArrow, modifiers: [])
                    Button("") { move(1) }.keyboardShortcut(.downArrow, modifiers: [])
                }
                .disabled(review.draft != nil)
                // Con algo abierto adentro (una confirmación, un comentario sin empezar), Esc cierra eso y no la hoja.
                Button("") {
                    if pendingChoice != nil {
                        pendingChoice = nil
                    } else if isClosing {
                        isClosing = false
                    } else if review.hasBlankDraft {
                        review.cancelDraft()
                    } else {
                        close()
                    }
                }
                .keyboardShortcut(.cancelAction)
            }
            .opacity(0)
            .frame(width: 0, height: 0)
        }
    }

    private var fileList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                let hasStaged = target.files.contains(where: \.staged)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(target.files.enumerated()), id: \.offset) { index, file in
                        if index == 0 || target.files[index - 1].staged != file.staged {
                            Text(Self.sectionTitle(staged: file.staged, hasStaged: hasStaged))
                                .font(HiveFont.heading)
                                .padding(.horizontal, 12)
                                .padding(.top, index == 0 ? 10 : 14)
                                .padding(.bottom, 4)
                        }
                        let badge = file.change.badge(staged: file.staged)
                        let comments = review.comments.filter { $0.path == file.change.path && $0.staged == file.staged }.count
                        HStack(spacing: 6) {
                            FileIcon(path: file.change.path, size: 15)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(file.change.fileName)
                                    .font(HiveFont.body)
                                    .lineLimit(1)
                                if !file.change.folder.isEmpty {
                                    Text(file.change.folder)
                                        .font(HiveFont.meta)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                }
                            }
                            Spacer(minLength: 4)
                            if comments > 0 {
                                Label("\(comments)", systemImage: "text.bubble.fill")
                                    .font(HiveFont.meta.monospacedDigit())
                                    .foregroundStyle(Theme.accent)
                                    .help(comments == 1 ? "Un comentario sin mandar" : "\(comments) comentarios sin mandar")
                                    .accessibilityLabel(comments == 1 ? "Un comentario sin mandar" : "\(comments) comentarios sin mandar")
                            }
                            Text(badge)
                                .font(HiveFont.mono.weight(.semibold))
                                .foregroundStyle(ChangeColors.color(for: badge))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(index == selected ? Theme.accentFill.opacity(0.22) : .clear)
                        .contentShape(Rectangle())
                        .onTapGesture { selected = index }
                        .id(index)
                    }
                }
                .padding(.bottom, 10)
            }
            .onChange(of: selected) { _, value in proxy.scrollTo(value) }
        }
    }

    /// Título de cada grupo de la lista, con los mismos nombres que el panel de cambios: «Preparados» y
    /// «Sin preparar», o «Cambios» si no hay nada preparado.
    static func sectionTitle(staged: Bool, hasStaged: Bool) -> String {
        staged ? String(localized: "Preparados") : ChangesList.unstagedTitle(hasStaged: hasStaged)
    }

    private func header(_ file: DiffTarget.File) -> some View {
        let badge = file.change.badge(staged: file.staged)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                FileIcon(path: file.change.path, size: 18)
                title(file.change)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .textSelection(.enabled)
                Text(badge)
                    .font(HiveFont.mono.weight(.semibold))
                    .foregroundStyle(ChangeColors.color(for: badge))
                if file.staged { Chip(text: String(localized: "Preparado")) }
                Spacer(minLength: 0)
                if let diff, !diff.lines.isEmpty {
                    Text("+\(diff.addedCount)").foregroundStyle(ChangeColors.color(for: "A"))
                    Text("−\(diff.removedCount)").foregroundStyle(ChangeColors.color(for: "D"))
                }
                Button(copied ? "Copiado" : "Copiar diff") { copyDiff(file) }
                    .disabled(diff?.raw.isEmpty ?? true)
                    .help("Copiar el diff de este archivo, por ejemplo para pegárselo a la IA")
                Button("Abrir en el editor") { openInEditor(file) }
                Button("Cerrar") { close() }
            }
            .font(HiveFont.body)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            if file.change.isConflict {
                conflictBar(file)
            }
        }
    }

    /// La ruta, con el nombre más grande que la carpeta: entera en esa letra se cortaba mucho antes.
    private func title(_ change: GitChange) -> Text {
        let name = change.fileName + (change.path.hasSuffix("/") ? "/" : "")
        let path = Text(change.path.dropLast(name.count)).foregroundStyle(.secondary) + Text(name).font(HiveFont.panelTitle)
        guard let original = change.originalPath else { return path }
        return Text(original).foregroundStyle(.secondary) + Text("  →  ").foregroundStyle(.tertiary) + path
    }

    /// Barra para resolver un conflicto sin salir de la hoja. «Usar la mía» y «Usar la de ellos» (y
    /// «Marcar resuelto» con marcadores todavía) piden confirmación en la misma barra: la hoja no
    /// puede mostrar alertas.
    private func conflictBar(_ file: DiffTarget.File) -> some View {
        let operation = store.dirStatus[target.directory]?.operation
        let done = resolved[file.change.path]
        let prompt = done == nil ? pendingChoice.flatMap { self.prompt(for: $0, file: file, operation: operation) } : nil
        return HStack(spacing: 8) {
            Image(systemName: done == nil ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(done == nil ? Theme.danger : ChangeColors.color(for: "A"))
            if let prompt, let choice = pendingChoice {
                Text(prompt.message)
                    .font(HiveFont.secondary.weight(.medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(prompt.message)
                Spacer(minLength: 8)
                Button("Cancelar") { pendingChoice = nil }
                Button(prompt.confirmTitle, role: .destructive) {
                    pendingChoice = nil
                    perform(choice, file: file, operation: operation)
                }
                .foregroundStyle(Theme.danger)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(done ?? operation.map { String(localized: "Archivo en conflicto · \($0.label)") } ?? String(localized: "Archivo en conflicto"))
                        .font(HiveFont.secondary.weight(.medium))
                        .lineLimit(1)
                    if done == nil, let resolveError {
                        Text(resolveError)
                            .font(HiveFont.meta)
                            .foregroundStyle(Theme.danger)
                            .lineLimit(2)
                            .textSelection(.enabled)
                            .help(resolveError)
                    }
                }
                Spacer()
                if done == nil {
                    if resolving { ProgressView().controlSize(.small) }
                    Button("Usar la mía") { ask(.mine, file: file, operation: operation) }
                        .help(operation == .rebase ? "Quedarte con tu versión (en un rebase, «theirs»)" : "Quedarte con la versión de HEAD (--ours)")
                    Button("Usar la de ellos") { ask(.theirs, file: file, operation: operation) }
                        .help(operation == .rebase ? "Quedarte con la versión de la rama de destino (en un rebase, «ours»)" : "Quedarte con la versión que se está trayendo (--theirs)")
                    Button("Marcar resuelto") { ask(.markResolved, file: file, operation: operation) }
                        .help("Ya lo arreglaste a mano: git add")
                }
            }
        }
        .font(HiveFont.secondary)
        .disabled(resolving)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Theme.danger.opacity(done == nil ? 0.1 : 0.03))
    }

    private func prompt(for choice: ConflictChoice, file: DiffTarget.File, operation: GitOperation?) -> ConflictPrompt? {
        ConflictPrompt.make(choice, fileName: file.change.fileName, code: file.change.code,
                            swapsOursAndTheirs: operation?.swapsOursAndTheirs == true, hasMarkers: ConflictPrompt.hasMarkers(diff))
    }

    /// Pide confirmación si hace falta; si no (marcar resuelto sin marcadores), lo hace directo.
    private func ask(_ choice: ConflictChoice, file: DiffTarget.File, operation: GitOperation?) {
        guard choice == .markResolved else {
            pendingChoice = choice
            return
        }
        // El diff que se ve puede ser de antes de que lo arreglaras en el editor (o seguir cargando):
        // se vuelve a leer antes de decidir si quedan marcadores.
        let index = selected
        resolving = true
        Task {
            let fresh = await Self.markResolvedCheck(file, in: target.directory, git: store.git)
            resolving = false
            guard selected == index else { return }
            diff = fresh.diff
            if fresh.prompt == nil {
                perform(.markResolved, file: file, operation: operation)
            } else {
                pendingChoice = .markResolved
            }
        }
    }

    /// El diff del archivo recién leído y, si todavía tiene marcadores de conflicto, la confirmación
    /// para marcarlo resuelto igual.
    static func markResolvedCheck(_ file: DiffTarget.File, in directory: String, git: GitClient) async -> (diff: FileDiff, prompt: ConflictPrompt?) {
        let diff = await Task.detached { git.diff(for: file.change, staged: file.staged, in: directory) }.value
        let prompt = ConflictPrompt.make(.markResolved, fileName: file.change.fileName, code: file.change.code,
                                         hasMarkers: ConflictPrompt.hasMarkers(diff))
        return (diff, prompt)
    }

    @ViewBuilder private var content: some View {
        if let diff {
            let file = target.files.indices.contains(selected) ? target.files[selected] : nil
            // Los comentarios del archivo, por la línea que tienen arriba. Con nil, los que ya no tienen dónde ir.
            let comments = Dictionary(grouping: review.comments.filter { isShown($0.path, staged: $0.staged) && $0.id != review.draft?.id }) {
                DiffComment.anchor(of: $0.lines, in: diff.lines)
            }
            let draft = review.draft.flatMap { isShown($0.path, staged: $0.staged) ? $0 : nil }
            let draftAnchor = draft.flatMap { DiffComment.anchor(of: $0.lines, in: diff.lines) }
            let outdated = VStack(spacing: 0) {
                ForEach(comments[nil] ?? []) { card($0, isOutdated: true) }
                if let draft, draftAnchor == nil { DiffCommentComposer(review: review, draft: draft) }
            }
            if let file, let done = resolved[file.change.path], diff.lines.isEmpty {
                placeholder(done, below: outdated)
            } else if let message = diff.message {
                placeholder(message, below: outdated)
            } else if diff.isBinary && diff.lines.isEmpty {
                placeholder(String(localized: "Archivo binario: no se puede mostrar el diff."), below: outdated)
            } else if diff.lines.isEmpty {
                placeholder(String(localized: "Sin diferencias para mostrar."), below: outdated)
            } else {
                let picked = picked(in: diff, draft: draftAnchor == nil ? nil : draft)
                ScrollView {
                    VStack(spacing: 0) {
                        outdated
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(diff.lines) { line in
                                // Una sola vista por línea: si no, la lista tendría que armarlas todas para contarlas.
                                VStack(alignment: .leading, spacing: 0) {
                                    DiffLineRow(line: line, isPicked: picked.contains(line.id), frames: frames, pick: { pick(from: $0, y: $1, extends: $2) },
                                                finish: finishPicking)
                                    ForEach(comments[line.id] ?? []) { card($0) }
                                    if let draft, draftAnchor == line.id { DiffCommentComposer(review: review, draft: draft) }
                                }
                            }
                            if diff.truncated {
                                Text("El diff es muy largo: se muestran las primeras \(GitParsing.maxDiffLines) líneas.")
                                    .font(HiveFont.meta)
                                    .foregroundStyle(.secondary)
                                    .padding(12)
                            }
                        }
                        .textSelection(.enabled)
                        .coordinateSpace(.named(DiffLineGutter.space))
                        .padding(.vertical, 6)
                    }
                }
                .background(Color(nsColor: .textBackgroundColor).opacity(0.4))
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func card(_ comment: DiffComment, isOutdated: Bool = false) -> some View {
        DiffCommentCard(comment: comment, showsCode: isOutdated, isOutdated: isOutdated, edit: { review.edit(comment.id) }) {
            review.remove([comment.id])
        }
    }

    // MARK: - Comentar

    private func isShown(_ path: String, staged: Bool) -> Bool {
        guard target.files.indices.contains(selected) else { return false }
        return target.files[selected].change.path == path && target.files[selected].staged == staged
    }

    /// Las líneas marcadas: las que estás eligiendo, o las del comentario que estás escribiendo.
    private func picked(in diff: FileDiff, draft: DiffReview.Draft?) -> Set<Int> {
        if let picking { return Set(diff.lines(from: picking.from, to: picking.to).map(\.id)) }
        guard let draft, let last = DiffComment.anchor(of: draft.lines, in: diff.lines) else { return [] }
        return Set((last - draft.lines.count + 1)...last)
    }

    /// `y`: por dónde va el mouse. `extends`: con ⇧, desde donde empezaba lo que ya estaba elegido.
    private func pick(from line: Int, y: CGFloat?, extends: Bool) {
        let to = y.flatMap(frames.line(at:)) ?? line
        guard extends, let diff, let draft = review.draft, isShown(draft.path, staged: draft.staged),
              let last = DiffComment.anchor(of: draft.lines, in: diff.lines) else {
            picking = (line, to)
            return
        }
        let first = last - draft.lines.count + 1
        picking = (to < first ? last : first, to)
    }

    private func finishPicking() {
        guard let picking, let diff, target.files.indices.contains(selected) else { return }
        self.picking = nil
        let lines = diff.lines(from: picking.from, to: picking.to)
        let file = target.files[selected]
        // Con ⇧ seguís escribiendo el mismo; también si todavía no habías puesto nada.
        if let draft = review.draft, isShown(draft.path, staged: draft.staged),
           review.hasBlankDraft || draft.lines.first?.id == lines.first?.id || draft.lines.last?.id == lines.last?.id {
            review.reselect(lines)
        } else {
            review.start(path: file.change.path, staged: file.staged, lines: lines)
        }
    }

    /// Lleva al archivo de un comentario, si sigue entre los cambios.
    private func opener(for comment: DiffComment) -> (() -> Void)? {
        guard let index = target.files.firstIndex(where: { $0.change.path == comment.path && $0.staged == comment.staged }) else { return nil }
        return { selected = index }
    }

    private func close() {
        if review.all.isEmpty { dismiss() } else { isClosing = true }
    }

    private func placeholder(_ text: String, below outdated: some View) -> some View {
        VStack(spacing: 0) {
            outdated
            placeholder(text)
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load() async {
        guard target.files.indices.contains(selected) else { return }
        diff = nil
        let file = target.files[selected]
        let dir = target.directory
        let git = store.git
        let base = target.base
        diff = await Task.detached {
            base.map { git.diff(for: file.change, since: $0, in: dir) } ?? git.diff(for: file.change, staged: file.staged, in: dir)
        }.value
    }

    private func move(_ delta: Int) {
        let next = selected + delta
        if target.files.indices.contains(next) { selected = next }
    }

    private func perform(_ choice: ConflictChoice, file: DiffTarget.File, operation: GitOperation?) {
        let resolution = ConflictPrompt.resolution(for: choice, swapsOursAndTheirs: operation?.swapsOursAndTheirs == true)
        let message = switch choice {
        case .mine: String(localized: "Te quedaste con tu versión.")
        case .theirs: String(localized: "Te quedaste con la versión de ellos.")
        case .markResolved: String(localized: "Marcado como resuelto: quedó preparado para el commit.")
        }
        resolve(file, resolution: resolution, message: message)
    }

    private func resolve(_ file: DiffTarget.File, resolution: ConflictResolution, message: String) {
        let git = store.git
        let dir = target.directory
        let path = file.change.path
        resolving = true
        resolveError = nil
        Task {
            let r = await Task.detached { git.resolveConflict(path: path, using: resolution, in: dir) }.value
            resolving = false
            if r.ok {
                resolved[path] = message
            } else {
                let detail = r.errorMessage.isEmpty ? String(localized: "git terminó con el código \(r.status).") : r.errorMessage
                resolveError = String(localized: "No pude resolverlo: \(detail)")
            }
            store.refreshGit()
            await load()
        }
    }

    private func copyDiff(_ file: DiffTarget.File) {
        guard let diff, !diff.raw.isEmpty else { return }
        ExternalApps.copyToPasteboard(diff.raw)
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
        }
    }

    private func openInEditor(_ file: DiffTarget.File) {
        let path = (target.directory as NSString).appendingPathComponent(file.change.path)
        ExternalApps.openInEditor(path)
    }
}

private struct DiffLineRow: View {
    let line: DiffLine
    let isPicked: Bool
    let frames: DiffLineFrames
    let pick: (Int, CGFloat?, Bool) -> Void
    let finish: () -> Void
    @State private var isHovered = false

    /// Azul de los encabezados de cada parte, legible en claro y en oscuro.
    static let hunkColor = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.55, green: 0.70, blue: 1.0, alpha: 1)
            : NSColor(srgbRed: 0.16, green: 0.36, blue: 0.78, alpha: 1)
    })

    var body: some View {
        if line.kind == .hunk {
            Text(line.text)
                .font(HiveFont.mono)
                .foregroundStyle(Self.hunkColor)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Self.hunkColor.opacity(0.1))
        } else {
            HStack(alignment: .top, spacing: 0) {
                if line.isCommentable {
                    DiffLineGutter(line: line, showsPlus: isHovered, pick: pick, finish: finish)
                } else {
                    Color.clear.frame(width: 104, height: 1)
                }
                Text(prefix)
                    .frame(width: 22)
                    .foregroundStyle(prefixColor)
                Text(line.text.isEmpty ? " " : line.text.replacingOccurrences(of: "\t", with: "    "))
                    .foregroundStyle(line.kind == .note ? Color.secondary : Color.primary)
                    .fontWeight(line.kind == .conflictMarker ? .semibold : .regular)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(HiveFont.mono)
            .padding(.vertical, 1)
            .background(background)
            .background(isPicked ? Theme.accentFill.opacity(0.2) : .clear)
            .overlay(alignment: .leading) {
                if isPicked { Theme.accent.frame(width: 3) }
            }
            .onHover { isHovered = $0 }
            .onGeometryChange(for: ClosedRange<CGFloat>.self) { geometry in
                let frame = geometry.frame(in: .named(DiffLineGutter.space))
                return frame.minY...frame.maxY
            } action: { frames[line.id] = $0 }
            .onDisappear { frames[line.id] = nil }
        }
    }

    private var prefix: String {
        switch line.kind {
        case .added: "+"
        case .removed: "−"
        case .conflictMarker: "!"
        default: ""
        }
    }

    private var prefixColor: Color {
        switch line.kind {
        case .added: ChangeColors.color(for: "A")
        case .conflictMarker: ChangeColors.color(for: "!")
        default: ChangeColors.color(for: "D")
        }
    }

    private var background: Color { DiffLineColors.background(line.kind) }
}

/// Fondo de cada línea del diff: verde lo agregado, rojo lo borrado y una franja gris en las marcas de
/// conflicto (<<<<<<<, =======, >>>>>>>), con su «!» rojo: en rojo se confundían con lo borrado.
enum DiffLineColors {
    static let markerNSColor = Theme.dynamicNSColor(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.1))

    static func background(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: Color(red: 0.25, green: 0.75, blue: 0.45).opacity(0.16)
        case .removed: Color(red: 0.90, green: 0.30, blue: 0.30).opacity(0.16)
        case .conflictMarker: Color(nsColor: markerNSColor)
        default: .clear
        }
    }
}
