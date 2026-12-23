import HiveCore
import SwiftUI

/// La hoja de una carrera: armarla, o comparar lo que hizo cada una.
struct RaceSheet: View {
    @Environment(AppStore.self) private var store
    let target: RaceTarget

    var body: some View {
        switch target {
        case .new: RaceForm()
        case .race(let id):
            if let race = store.races.first(where: { $0.id == id }) { RaceComparison(race: race) }
        }
    }
}

// MARK: - Armarla

private struct RaceForm: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    struct Runner: Identifiable {
        let id = UUID()
        var kind: SessionKind
        var model: String?
    }

    @State private var prompt: String?
    @State private var projectId: UUID?
    @State private var base: String?
    @State private var branches: [String] = []
    @State private var runners: [Runner] = []
    @State private var permissions: AgentPermissions? = .auto
    @State private var command: String?
    @State private var commands: [(value: String, label: String)] = []
    @State private var untrusted: [FolderTrustNotice.Pair] = []

    var body: some View {
        let availability = AgentAvailability.shared(for: store)
        VStack(spacing: 0) {
            SheetTitle(String(localized: "Nueva carrera"))
            Text("El mismo pedido a dos o tres IAs a la vez, para quedarte con el mejor resultado. Cada una trabaja en su propia copia y gasta de su límite.")
                .font(HiveFont.secondary)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 4)
            Form {
                Section("Pedido") {
                    SessionPromptField(prompt: $prompt, height: 100, placeholder: String(localized: "Qué querés que hagan."), takesFocus: true)
                }
                Section("Quiénes corren") {
                    ForEach($runners) { $runner in
                        RunnerRow(runner: $runner, availability: availability, remove: runners.count > Race.sizes.lowerBound ? { runners.removeAll { $0.id == runner.id } } : nil)
                    }
                    if runners.count < Race.sizes.upperBound {
                        Button("Agregar otra") { runners.append(Runner(kind: nextKind(availability))) }
                    }
                    if !untrusted.isEmpty { FolderTrustNotice(pairs: untrusted) }
                }
                Section {
                    Picker("Proyecto", selection: $projectId) {
                        ForEach(store.repoProjects) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Picker("Salen de", selection: $base) {
                        Text("La rama principal").tag(String?.none)
                        if !branches.isEmpty { Divider() }
                        ForEach(branches, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    Picker("Permisos", selection: $permissions) {
                        Text(SessionOptionRows.usual).tag(AgentPermissions?.none)
                        Divider()
                        ForEach(offered, id: \.self) { Text($0.label(for: runners.first?.kind ?? .claude)).tag(Optional($0)) }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        SessionOptionPicker(title: String(localized: "Comprobar al final con"), example: "npm test", value: $command, options: commands,
                                            none: String(localized: "Nada"))
                        Text("Corre ese comando en la copia de cada una, cuando terminan todas, y te dice cuál pasa.")
                            .font(HiveFont.meta)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            .formStyle(.grouped)
            HStack(spacing: 10) {
                Text("⌘↩ para empezar")
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 8)
                Button("Cancelar", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Empezar") { start() }
                    .buttonStyle(.hiveProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canStart(availability))
            }
            .padding([.horizontal, .bottom], 20)
            .padding(.top, 4)
        }
        .frame(width: 560)
        .onAppear {
            availability.refreshIfStale()
            guard runners.isEmpty else { return }
            projectId = (store.currentProjectId.flatMap(store.project).flatMap { $0.isScratch ? nil : $0 } ?? store.repoProjects.first)?.id
            for _ in 0..<Race.sizes.lowerBound { runners.append(Runner(kind: nextKind(availability))) }
        }
        .onChange(of: runners.map(\.kind)) { if let chosen = permissions, !offered.contains(chosen) { permissions = .auto } }
        .findsUntrusted(projectId.map { project in
            Errand.agents.filter { kind in runners.contains { $0.kind == kind } }.map { .init(kind: $0, project: project) }
        } ?? [], store: store, into: $untrusted)
        .task(id: projectId) {
            base = nil
            command = nil
            guard let project = projectId.flatMap(store.project) else { return }
            let git = store.git
            // De lo sugerido, lo que termina y dice si está bien: un servidor no.
            let suggested = store.commandSuggestions(for: project).filter { item in ["test", "lint", "build", "pest", "pint"].contains { item.command.lowercased().contains($0) } }
            commands = project.commands.map { ($0.command, $0.name) } + suggested.map { ($0.command, "\($0.name) · \($0.command)") }
            let found = await Task.detached { git.localBranches(project.path) }.value
            if !Task.isCancelled { branches = found }
        }
    }

    /// La primera instalada que todavía no corre.
    private func nextKind(_ availability: AgentAvailability) -> SessionKind {
        let installed = Errand.agents.filter { availability.isInstalled($0) }
        return installed.first { kind in !runners.contains { $0.kind == kind } } ?? installed.first ?? .claude
    }

    /// Los permisos que tienen todas.
    private var offered: [AgentPermissions] {
        AgentPermissions.allCases.filter { option in runners.allSatisfy { AgentPermissions.offered(by: $0.kind).contains(option) } }
    }

    private func canStart(_ availability: AgentAvailability) -> Bool {
        let start = SessionStart(prompt: prompt)
        return start.cleaned?.prompt != nil && !start.isPromptTooLong && projectId != nil && runners.allSatisfy { availability.isInstalled($0.kind) }
    }

    private func start() {
        guard canStart(AgentAvailability.shared(for: store)), let projectId, let prompt = SessionStart(prompt: prompt).cleaned?.prompt else { return }
        store.startRace(Race(projectId: projectId, prompt: prompt, runners: runners.map { ($0.kind, $0.model) }, permissions: permissions, base: base, command: command))
        dismiss()
    }
}

/// Una de las que corren: qué IA y con qué modelo.
private struct RunnerRow: View {
    @Environment(AppStore.self) private var store
    @Binding var runner: RaceForm.Runner
    let availability: AgentAvailability
    let remove: (() -> Void)?
    @State private var models: [AgentModel] = []

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Errand.agents) { option in
                SessionChoiceChip(kind: option, selected: runner.kind == option, installed: availability.isInstalled(option),
                                  purpose: String(localized: "Usar \(option.label)")) {
                    guard runner.kind != option else { return }
                    runner.kind = option
                    runner.model = nil
                }
            }
            Spacer(minLength: 8)
            Picker("Modelo", selection: $runner.model) {
                Text("Modelo de siempre").tag(String?.none)
                if !models.isEmpty { Divider() }
                ForEach(models, id: \.id) { Text($0.name).tag(Optional($0.id)) }
            }
            .labelsHidden()
            .fixedSize()
            if let remove { Button("Sacar", action: remove) }
        }
        .task(id: runner.kind) {
            let (kind, agents) = (runner.kind, store.environment.agents)
            let found = await Task.detached(priority: .userInitiated) { AgentCatalog.models(for: kind, agents: agents) }.value
            if !Task.isCancelled { models = found }
        }
    }
}

// MARK: - En el Inicio

/// Una carrera en el Inicio: cómo va cada una.
struct RacePanel: View {
    @Environment(AppStore.self) private var store
    @Environment(\.hiveNow) private var fixedNow
    let race: Race

    var body: some View {
        let texts = ErrandTexts(now: fixedNow ?? store.environment.now(), calendar: store.environment.calendar)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "flag.checkered")
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                Text("Carrera").font(HiveFont.heading)
                Text([race.title, store.project(race.projectId)?.name].compactMap(\.self).joined(separator: " · "))
                    .font(HiveFont.secondary)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .help(race.entries.first?.start.prompt ?? "")
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    if race.isRunning, race.chosen == nil {
                        Button("Frenar") { store.stopRace(race) }
                            .help("Corta las que siguen trabajando. Lo hecho queda.")
                    } else {
                        Button("Sacar") { store.removeRace(race) }
                            .help("Sacarla del Inicio. Las ramas y las sesiones quedan.")
                    }
                    if race.chosen == nil {
                        Button("Comparar") { store.raceTarget = .race(race.id) }
                            .buttonStyle(.hiveProminent)
                    }
                }
                .controlSize(.small)
                .fixedSize()
            }
            if let winner = race.entries.first(where: { $0.id == race.chosen }) {
                leftovers(winner)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(race.entries) { ErrandRow(errand: $0, texts: texts, title: $0.runnerName, place: RaceCheck.text(race, $0) ?? "") }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hiveCard()
    }

    /// Ya elegiste: lo que queda es decidir qué hacer con las copias de las otras.
    private func leftovers(_ winner: Errand) -> some View {
        let left = race.others.filter { store.errandBranch($0) != nil }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Te quedaste con \(winner.runnerName). Las copias de las otras siguen en el disco: si no las necesitás, quitalas.")
                .font(HiveFont.secondary)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                ForEach(left) { errand in
                    Button("Quitar la rama de \(errand.runnerName)…") {
                        if let branch = store.errandBranch(errand) { store.requestRemoval(.branch(branch.id)) }
                    }
                }
            }
            .controlSize(.small)
        }
    }
}

/// Cómo salió la comprobación de una, en palabras.
enum RaceCheck {
    static func text(_ race: Race, _ errand: Errand) -> String? {
        guard let command = race.command else { return nil }
        if race.checking == errand.id { return String(localized: "Comprobando con «\(command)»…") }
        return switch race.checks[errand.id] {
        case .passed: String(localized: "Pasa «\(command)»")
        case .failed: String(localized: "No pasa «\(command)»")
        case .stopped: String(localized: "Se cortó «\(command)»")
        case nil: errand.phase == .done ? String(localized: "Se comprueba cuando terminen todas") : nil
        }
    }
}

// MARK: - Comparar

/// Lo que hizo cada una, lado a lado.
private struct RaceComparison: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hiveNow) private var fixedNow
    let race: Race
    @State private var changes: [UUID: BranchChanges] = [:]
    @State private var selected: String?
    @State private var diffs: [UUID: FileDiff] = [:]
    /// Elegiste una con otra todavía trabajando.
    @State private var confirming: Errand?

    var body: some View {
        let texts = ErrandTexts(now: fixedNow ?? store.environment.now(), calendar: store.environment.calendar)
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(race.title)
                        .font(HiveFont.title)
                        .lineLimit(1)
                        .help(race.entries.first?.start.prompt ?? "")
                    Text(origin)
                        .font(HiveFont.secondary)
                        .foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 8)
                Button("Cerrar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(20)
            HStack(alignment: .top, spacing: 12) {
                ForEach(race.entries) { column($0, texts) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            if files.isEmpty {
                Text(race.isRunning ? "Todavía no cambiaron ningún archivo." : "Ninguna cambió archivos.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    fileList
                        .frame(width: 230)
                        .background(Color.primary.opacity(0.03))
                    ForEach(race.entries) { errand in
                        Divider()
                        fileColumn(errand)
                    }
                }
            }
        }
        .frame(minWidth: 860, idealWidth: 1180, maxWidth: .infinity, minHeight: 520, idealHeight: 740, maxHeight: .infinity)
        .task(id: race.entries.map(\.phase)) { await loadChanges() }
        .task(id: DiffKey(path: selected, changes: changes)) { await loadDiffs() }
        .confirmationDialog(confirming.map { String(localized: "¿Quedarte con \($0.runnerName)?") } ?? "",
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { errand in
            Button("Quedarme con esta") { store.chooseInRace(race, errand) }
            Button("Cancelar", role: .cancel) {}
        } message: { _ in
            Text("Hay otra que no terminó, o que seguiste usando: se frena. No se borra nada.")
        }
    }

    private struct DiffKey: Equatable {
        let path: String?
        let changes: [UUID: BranchChanges]
    }

    private var origin: String {
        let project = store.project(race.projectId)?.name ?? String(localized: "Proyecto quitado")
        guard let commit = race.baseCommit else { return project }
        return String(localized: "\(project) · todas salen del commit \(String(commit.prefix(7)))")
    }

    /// Los archivos que tocó alguna, primero los que tocaron más.
    private var files: [(path: String, runners: [Errand])] {
        var runners: [String: [Errand]] = [:]
        for errand in race.entries { for change in changes[errand.id]?.changes ?? [] { runners[change.path, default: []].append(errand) } }
        return runners.map { ($0.key, $0.value) }.sorted { ($1.1.count, $0.0) < ($0.1.count, $1.0) }
    }

    private func column(_ errand: Errand, _ texts: ErrandTexts) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AgentLogo(kind: errand.kind, size: 18)
                Text(errand.runnerName)
                    .font(HiveFont.heading)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if errand.phase != .done { StatusGlyphView(glyph: errand.glyph, size: 11) }
            }
            Text(texts.detail(errand, doing: errand.sessionId.flatMap { store.runtimes[$0]?.doing }))
                .font(HiveFont.secondary)
                .foregroundStyle(errand.phase == .failed ? Theme.danger : errand.needsYou ? Color.primary : Theme.secondaryText)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if let check = RaceCheck.text(race, errand) {
                HStack(spacing: 6) {
                    if race.checking == errand.id {
                        ProgressView().controlSize(.mini)
                    } else if let result = race.checks[errand.id] {
                        Image(systemName: result == .passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(result == .passed ? ChangeColors.color(for: "A") : Theme.danger)
                            .accessibilityHidden(true)
                    }
                    Text(check)
                        .font(HiveFont.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let run = store.checkRun(of: errand) {
                        Button("Ver salida") {
                            store.closeErrandSheets { store.showRun(run.id) }
                        }
                    }
                    if race.checks[errand.id] != nil { Button("Correr de nuevo") { store.recheck(errand, in: race) } }
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Button("Quedarme con esta") {
                    if store.losesWork(in: race, choosing: errand) { confirming = errand } else { store.chooseInRace(race, errand) }
                }
                .buttonStyle(.hiveProminent)
                .disabled(errand.sessionId == nil)
                .help("Seguís en esta rama. Las otras se archivan, sin borrar nada.")
                Button(errand.needsYou ? "Contestar" : "Abrir") { store.openErrand(errand) }
                    .disabled(errand.sessionId == nil)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .hiveCard()
    }

    private var fileList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(files, id: \.path) { file in
                    HStack(spacing: 6) {
                        FileIcon(path: file.path, size: 15)
                        VStack(alignment: .leading, spacing: 0) {
                            Text((file.path as NSString).lastPathComponent)
                                .font(HiveFont.body)
                                .lineLimit(1)
                            let folder = (file.path as NSString).deletingLastPathComponent
                            if !folder.isEmpty {
                                Text(folder)
                                    .font(HiveFont.meta)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                        }
                        Spacer(minLength: 4)
                        HStack(spacing: 3) { ForEach(file.runners) { AgentLogo(kind: $0.kind, size: 12) } }
                            .accessibilityElement()
                            .accessibilityLabel(file.runners.map(\.runnerName).joined(separator: ", "))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(file.path == selected ? Theme.accentFill.opacity(0.22) : .clear)
                    .contentShape(Rectangle())
                    .onTapGesture { selected = file.path }
                    .accessibilityAddTraits(file.path == selected ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(.vertical, 8)
        }
    }

    private func fileColumn(_ errand: Errand) -> some View {
        let diff = diffs[errand.id]
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                AgentLogo(kind: errand.kind, size: 14)
                Text(errand.runnerName).font(HiveFont.secondary.weight(.medium))
                Spacer(minLength: 4)
                if let diff, !diff.lines.isEmpty {
                    Text("+\(diff.addedCount) −\(diff.removedCount)")
                        .font(HiveFont.meta.monospacedDigit())
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            Divider()
            if let diff, !diff.lines.isEmpty {
                PlainDiff(diff: diff)
            } else {
                Text(message(diff, errand))
                    .font(HiveFont.secondary)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func message(_ diff: FileDiff?, _ errand: Errand) -> String {
        guard changes[errand.id]?.changes.contains(where: { $0.path == selected }) == true else { return String(localized: "No tocó este archivo.") }
        guard let diff else { return "" }
        return diff.message ?? (diff.isBinary ? String(localized: "Archivo binario: no se puede mostrar el diff.") : String(localized: "Sin diferencias para mostrar."))
    }

    private func loadChanges() async {
        let git = store.git
        let folders = race.entries.compactMap { errand in store.errandBranch(errand)?.worktreePath.map { (errand.id, $0) } }
        guard let base = race.baseCommit else { return }
        let found = await Task.detached(priority: .userInitiated) {
            Dictionary(folders.compactMap { id, folder in git.changes(since: base, in: folder).map { (id, $0) } }, uniquingKeysWith: { first, _ in first })
        }.value
        guard !Task.isCancelled else { return }
        changes = found
        if selected == nil || !files.contains(where: { $0.path == selected }) { selected = files.first?.path }
    }

    private func loadDiffs() async {
        guard let selected, let base = race.baseCommit else { return diffs = [:] }
        let git = store.git
        let targets = race.entries.compactMap { errand -> (UUID, String, GitChange)? in
            guard let change = changes[errand.id]?.changes.first(where: { $0.path == selected }), let folder = store.errandBranch(errand)?.worktreePath else { return nil }
            return (errand.id, folder, change)
        }
        let found = await Task.detached(priority: .userInitiated) {
            Dictionary(targets.map { ($0.0, git.diff(for: $0.2, since: base, in: $0.1)) }, uniquingKeysWith: { first, _ in first })
        }.value
        if !Task.isCancelled { diffs = found }
    }
}

/// Un diff para leer, angosto: sin comentarios ni conflictos.
private struct PlainDiff: View {
    let diff: FileDiff

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(diff.lines) { line in
                    HStack(alignment: .top, spacing: 0) {
                        Text((line.newNumber ?? line.oldNumber).map(String.init) ?? "")
                            .foregroundStyle(.tertiary)
                            .frame(width: 38, alignment: .trailing)
                        Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : "")
                            .foregroundStyle(ChangeColors.color(for: line.kind == .added ? "A" : "D"))
                            .frame(width: 18)
                        Text(line.text.isEmpty ? " " : line.text.replacingOccurrences(of: "\t", with: "    "))
                            .foregroundStyle(line.kind == .hunk || line.kind == .note ? Color.secondary : Color.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(HiveFont.mono)
                    .padding(.vertical, 1)
                    .background(DiffLineColors.background(line.kind))
                }
                if diff.truncated {
                    Text("El diff es muy largo: se muestran las primeras \(GitParsing.maxDiffLines) líneas.")
                        .font(HiveFont.meta)
                        .foregroundStyle(.secondary)
                        .padding(12)
                }
            }
            .textSelection(.enabled)
            .padding(.vertical, 6)
        }
    }
}
