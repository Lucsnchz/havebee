import AppKit
import HiveCore
import SwiftUI

/// La hoja de «Seguir en otro dispositivo»: mandar sesiones o traer las que llegaron.
struct HandoffSheetView: View {
    let sheet: HandoffSheet

    var body: some View {
        switch sheet {
        case .send(let preselected): HandoffSendView(selected: preselected)
        case .receive(let id): HandoffReceiveView(packageId: id)
        }
    }
}

// MARK: - Mandar

private struct HandoffSendView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<UUID>

    init(selected: Set<UUID>) {
        _selected = State(initialValue: selected)
    }

    var body: some View {
        let candidates = store.handoffCandidates
        let chosen = candidates.map(\.session.id).filter(selected.contains)
        let progress = store.handoffProgress
        VStack(alignment: .leading, spacing: 16) {
            HandoffHeader(icon: "icloud.and.arrow.up", title: String(localized: "Seguir en otro dispositivo"),
                          subtitle: String(localized: "Las sesiones que elijas se cierran acá y viajan por \(store.handoffFolderLabel) con su conversación, su historial y tu trabajo sin subir."))
            Divider()
            if let progress {
                HandoffProgressView(progress: progress, sending: true)
            } else if candidates.isEmpty {
                Text("No hay sesiones para pasar.")
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    SectionTitle(String(localized: "Sesiones"))
                    Spacer()
                    Button(chosen.count == candidates.count ? "Ninguna" : "Todas") {
                        selected = chosen.count == candidates.count ? [] : Set(candidates.map(\.session.id))
                    }
                    .buttonStyle(.link)
                    .font(HiveFont.secondary)
                }
                HandoffList(count: candidates.count) {
                        ForEach(candidates, id: \.session.id) { candidate in
                            HandoffRow(kind: candidate.session.kind, name: candidate.session.name,
                                       place: place(candidate.project, candidate.branch), isOn: binding(candidate.session.id)) {
                                if let rt = store.runtimes[candidate.session.id], rt.isRunning {
                                    StatusIndicator(status: rt.status, unseen: rt.unseen, kind: candidate.session.kind,
                                                    background: rt.backgroundAgents > 0)
                                }
                            } detail: {
                                if !candidate.session.kind.carriesConversation {
                                    Text("Viaja el historial de Havebee; \(candidate.session.kind.label) no puede retomar su conversación en otro dispositivo.")
                                }
                            }
                        }
                }
                Text("No viajan .env, claves, dependencias ni la base de datos. Si una sesión está trabajando, se corta acá y la retomás en el otro dispositivo.")
                    .font(HiveFont.meta)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack(spacing: 10) {
                HandoffFolderMenu()
                    .disabled(progress != nil)
                Spacer()
                if let progress {
                    if progress.isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        if case .failed = progress.phase {
                            Button("Volver") { store.handoffProgress = nil }
                        }
                        Button("Listo") { dismiss() }
                            .buttonStyle(.hiveProminent)
                            .keyboardShortcut(.defaultAction)
                    }
                } else {
                    Button("Cancelar", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button(chosen.count == 1 ? "Pasar 1 sesión" : "Pasar \(chosen.count) sesiones") {
                        Task { await store.sendToOtherMac(chosen) }
                    }
                    .buttonStyle(.hiveProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty)
                }
            }
        }
        .padding(24)
        .frame(width: 560)
        .interactiveDismissDisabled(progress?.isBusy == true)
    }

    private func binding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { selected.contains(id) },
                set: { on in if on { selected.insert(id) } else { selected.remove(id) } })
    }

    private func place(_ project: Project, _ branch: Branch) -> String {
        project.isScratch ? project.name : "\(project.name) · \(branch.name)"
    }
}

// MARK: - Traer

private struct HandoffReceiveView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hiveNow) private var hiveNow
    let packageId: UUID
    /// Se guarda al abrir: al terminar, el paquete deja de estar en la lista de llegadas.
    @State private var package: HandoffPackage?
    @State private var selected: Set<UUID> = []
    @State private var destinations: [UUID: HandoffDestination]?

    var body: some View {
        let progress = store.handoffProgress
        let chosen = package?.manifest.items.map(\.id).filter(selected.contains) ?? []
        VStack(alignment: .leading, spacing: 16) {
            HandoffHeader(icon: "icloud.and.arrow.down", title: String(localized: "Traer de otro dispositivo"), subtitle: subtitle)
            Divider()
            if let progress {
                HandoffProgressView(progress: progress, sending: false)
            } else if let package {
                SectionTitle(String(localized: "Sesiones"))
                HandoffList(count: package.manifest.items.count) {
                        ForEach(package.manifest.items) { item in
                            let destination = destinations?[item.id]
                            HandoffRow(kind: item.session.kind, name: item.session.name, place: place(item),
                                       isOn: binding(item.id)) {
                                EmptyView()
                            } detail: {
                                if let code = item.code, let summary = Self.codeSummary(code) {
                                    Text(summary)
                                }
                                destinationText(destination)
                            }
                            .disabled(destination?.isBlocked ?? true)
                        }
                }
                Text("Si en esta Mac tenés cambios sin commitear en esas carpetas, quedan guardados en un git stash. Lo que se clona no trae .env, dependencias ni base de datos.")
                    .font(HiveFont.meta)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Estas sesiones ya no están en camino: puede que las hayas traído o retomado en el otro dispositivo.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack(spacing: 10) {
                Spacer()
                if let progress {
                    if progress.isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Listo") { dismiss() }
                            .buttonStyle(.hiveProminent)
                            .keyboardShortcut(.defaultAction)
                    }
                } else {
                    Button(package == nil ? "Cerrar" : "Ahora no", role: .cancel) {
                        store.dismissIncoming(packageId)
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                    .help("No se vuelve a ofrecer hasta que reabras Havebee. Archivo › Traer de otro dispositivo… la muestra igual.")
                    if package != nil {
                        Button(chosen.count == 1 ? "Traer 1 sesión" : "Traer \(chosen.count) sesiones") {
                            Task { await store.receiveFromOtherMac(packageId, sessions: Set(chosen)) }
                        }
                        .buttonStyle(.hiveProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(chosen.isEmpty || destinations == nil)
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 560)
        .interactiveDismissDisabled(progress?.isBusy == true)
        .task { await load() }
    }

    private var subtitle: String {
        guard let manifest = package?.manifest else { return String(localized: "Las sesiones que mandaste desde tu otro dispositivo.") }
        let when = RelativeTime.string(manifest.createdAt, relativeTo: hiveNow ?? Date())
        return String(localized: "De «\(manifest.machine.name)», \(when). Cada sesión vuelve con su conversación, su rama y tus cambios sin commitear.")
    }

    private func load() async {
        guard package == nil, let found = store.incomingHandoffs.first(where: { $0.id == packageId }) else { return }
        package = found
        selected = Set(found.manifest.items.map(\.id))
        let located = await store.handoffDestinations(found)
        selected.subtract(located.filter { $0.value.isBlocked }.keys)
        destinations = located
    }

    private func binding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { selected.contains(id) },
                set: { on in if on { selected.insert(id) } else { selected.remove(id) } })
    }

    private func place(_ item: HandoffItem) -> String {
        item.project.isScratch ? item.project.name : "\(item.project.name) · \(item.branch.name)"
    }

    @ViewBuilder
    private func destinationText(_ destination: HandoffDestination?) -> some View {
        switch destination {
        case nil:
            Text("Buscando dónde va…")
        case .project(let path)?:
            Text("En \(path.tildePath)")
        case .folder(let path)?:
            Text("En \(path.tildePath) (se suma a Havebee)")
        case .clone(let path)?:
            Text("Se clona en \(path.tildePath)")
                .foregroundStyle(Theme.info)
        case .blocked(let message)?:
            Text(message)
                .foregroundStyle(Theme.danger)
        }
    }

    /// «3 archivos sin commitear · 2 commits sin subir», o nil si no hay nada.
    static func codeSummary(_ code: HandoffCode) -> String? {
        var parts: [String] = []
        if code.changedFiles > 0 {
            parts.append(code.changedFiles == 1 ? String(localized: "1 archivo sin commitear") : String(localized: "\(code.changedFiles) archivos sin commitear"))
        }
        if code.unpushedCommits > 0 {
            parts.append(code.unpushedCommits == 1 ? String(localized: "1 commit sin subir") : String(localized: "\(code.unpushedCommits) commits sin subir"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Piezas

private struct HandoffHeader: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(HiveFont.title)
            Text(subtitle)
                .font(HiveFont.secondary)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Las sesiones una abajo de la otra; con muchas, en un recuadro con scroll (sin dejar un hueco con pocas).
private struct HandoffList<Content: View>: View {
    let count: Int
    @ViewBuilder var content: Content

    var body: some View {
        if count > 4 {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) { content }
            }
            .frame(height: 300)
        } else {
            VStack(alignment: .leading, spacing: 6) { content }
        }
    }
}

/// Una sesión con su casilla: logo, nombre, dónde está y detalles abajo.
private struct HandoffRow<Trailing: View, Detail: View>: View {
    let kind: SessionKind
    let name: String
    let place: String
    @Binding var isOn: Bool
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var detail: Detail

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(alignment: .top, spacing: 8) {
                AgentLogo(kind: kind, size: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(HiveFont.body)
                        .lineLimit(1)
                    Text(place)
                        .font(HiveFont.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    detail
                        .font(HiveFont.meta)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                trailing
            }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(Color.primary.opacity(isOn ? 0.05 : 0), in: RoundedRectangle(cornerRadius: HiveCard.rowRadius, style: .continuous))
    }
}

/// Cómo va lo que se está mandando o trayendo, y lo que salió mal.
private struct HandoffProgressView: View {
    let progress: HandoffProgress
    let sending: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch progress.phase {
            case .working(let message):
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(message)
                }
            case .downloading:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Bajando de iCloud… Si las sesiones son grandes, puede tardar unos minutos.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .uploading(let uploaded, let total):
                VStack(alignment: .leading, spacing: 8) {
                    Label("Guardadas. iCloud las está subiendo.", systemImage: "icloud.and.arrow.up")
                        .font(HiveFont.heading)
                    if total > 0 {
                        ProgressView(value: Double(uploaded), total: Double(total))
                        Text("\(Self.bytes(uploaded)) de \(Self.bytes(total))")
                            .font(HiveFont.meta)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text("Podés cerrar esta ventana, pero no apagues ni duermas esta Mac hasta que termine.")
                        .font(HiveFont.secondary)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .done:
                VStack(alignment: .leading, spacing: 6) {
                    Label {
                        Text(sending ? "Listo: ya están en iCloud." : "Listo: ya están acá.")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                    }
                    .font(HiveFont.heading)
                    Text(sending
                         ? "En tu otro dispositivo, abrí Havebee: te va a ofrecer traerlas. Acá quedan marcadas «En tu otro dispositivo»."
                         : "Las que estaban trabajando te esperan en el Inicio: siguen cuando tocás «Retomar».")
                        .font(HiveFont.secondary)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .failed(let message):
                Label {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .foregroundStyle(Theme.danger)
            }
            if !progress.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(progress.notes, id: \.self) { note in
                        Label {
                            Text(note).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "info.circle")
                        }
                    }
                }
                .font(HiveFont.secondary)
            }
            if !progress.failures.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(sending ? "No se pudieron pasar:" : "No se pudieron traer:")
                        .font(HiveFont.heading)
                    ForEach(progress.failures) { failure in
                        Text("«\(failure.name)»: \(failure.message)")
                            .font(HiveFont.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .foregroundStyle(Theme.danger)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}

/// «Por iCloud Drive ▾»: elegir otra carpeta sincronizada si no usás iCloud.
private struct HandoffFolderMenu: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Menu {
            Button("Elegir otra carpeta sincronizada…") { store.chooseHandoffFolder() }
            Button("Usar iCloud Drive") { store.useICloudForHandoff() }
        } label: {
            Label("Por \(store.handoffFolderLabel)", systemImage: "folder")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Las dos computadoras tienen que usar la misma carpeta")
    }
}

// MARK: - Aviso de llegada

/// Cápsula arriba al centro: «Llegaron 3 sesiones de “Mac de la oficina” · Ver».
struct IncomingHandoffBanner: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if store.offersHandoff, store.handoffSheet == nil, let package = store.incomingHandoffs.first {
                let count = package.manifest.items.count
                let from = package.manifest.machine.name
                HStack(spacing: 10) {
                    Image(systemName: "icloud.and.arrow.down")
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                    Text(count == 1 ? "Llegó 1 sesión de «\(from)»" : "Llegaron \(count) sesiones de «\(from)»")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Button("Ver") { store.openReceive(package.id) }
                        .buttonStyle(.plain)
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.accent)
                    Button {
                        store.dismissIncoming(package.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(HiveIcon.mark)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Ahora no")
                    .accessibilityLabel("Ahora no")
                }
                .font(HiveFont.body)
                .padding(.leading, 14)
                .padding(.trailing, 12)
                .padding(.vertical, 9)
                .hiveFloating(dark: true)
                .transition(.floating(from: .top, reduceMotion: reduceMotion))
                .id(package.id)
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.incomingHandoffs.first?.id)
    }
}

// MARK: - Sesión en el otro dispositivo

/// En lugar de la terminal, para una sesión que pasaste a otro dispositivo.
struct SentAwayPlaceholder: View {
    @Environment(AppStore.self) private var store
    @Environment(\.hiveNow) private var hiveNow
    let sessionId: UUID
    let sent: SentAway

    var body: some View {
        ContentUnavailableView {
            Label("En tu otro dispositivo", systemImage: "icloud.and.arrow.up")
        } description: {
            Text("La pasaste \(RelativeTime.string(sent.at, relativeTo: hiveNow ?? Date())). Seguila allá: cuando la pases de vuelta, la traés acá con todo.")
        } actions: {
            Button("Retomar acá igual") { store.resumeHere(sessionId) }
                .help("Si todavía no la trajiste en el otro dispositivo, deja de ofrecerse allá. Si ya la trajiste, quedan dos copias que siguen por separado.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .surfaceBackground()
    }
}

extension SessionKind {
    /// Su conversación se puede retomar en otro dispositivo (Gemini y la terminal llevan solo el historial).
    var carriesConversation: Bool {
        switch self {
        case .claude, .codex, .grok: true
        case .gemini, .shell: false
        }
    }
}
