import HiveCore
import SwiftUI

struct NewBranchSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let projectId: UUID
    var initialBranch: String? = nil

    /// Lo último que elegiste (contratos de UserDefaults: newBranchMode y newBranchFirstSession).
    @AppStorage("newBranchMode") private var storedMode = BranchMode.worktree.rawValue
    /// rawValue de SessionKind, o "" para ninguna.
    @AppStorage("newBranchFirstSession") private var storedFirstSession = SessionKind.claude.rawValue
    @FocusState private var nameFocused: Bool

    @State private var isNew = true
    @State private var name = ""
    @State private var base = ""
    /// Cambiaste «Desde» a mano: el fetch en segundo plano ya no lo toca.
    @State private var baseTouched = false
    @State private var existing = ""
    @State private var localBranches: [String] = []
    @State private var remoteBranches: [String] = []
    @State private var worktrees: [GitWorktree] = []
    @State private var defaultRemote: String?
    @State private var loading = true
    @State private var fetching = false
    @State private var noCommits = false
    @State private var busy = false
    @State private var error: String?
    @State private var nameError: String?
    /// El pedido y las opciones de la primera sesión.
    @State private var firstStart = SessionStart()
    @State private var startOptions = false

    // Carpeta, Herd y preparación.
    @State private var herd: HerdSites?
    /// Herd sirve la carpeta padre del proyecto (se calcula al cargar, fuera del hilo principal).
    @State private var herdServesParent = false
    /// El sitio de la carpeta principal tiene HTTPS en Herd.
    @State private var mainHasCert = false
    /// Nombre y carpeta con los que se calcularon la validación, las rutas y el comando de preparación.
    @State private var derivedKey = ""
    @State private var location: WorktreeLocation = .nested
    @State private var locationTouched = false
    @State private var siblingPath = ""
    @State private var nestedPath = ""
    @State private var copyIgnored = true
    @State private var includeFiles: [String]?
    @State private var runSetup = true
    @State private var setupCommand = ""
    @State private var setupEdited = false
    @State private var setupOrigin: ProjectScripts.Origin?
    @State private var isLaravel = false
    @State private var setupDetails = false
    @State private var setupURL: String?
    /// Copiar la base del principal para la rama (se recuerda para la próxima).
    @AppStorage("worktreeOwnDatabase") private var ownDatabase = true
    /// La copia que se haría, si el proyecto usa SQLite o MySQL en esta Mac.
    @State private var databasePreview: WorktreeDatabase?

    var body: some View {
        let project = store.project(projectId)
        VStack(spacing: 0) {
            SheetTitle(String(localized: "Nueva rama en \(project?.name ?? "")"))
            Form {
                Section {
                    Picker("Origen", selection: $isNew) {
                        Text("Nueva rama").tag(true)
                        Text("Rama existente").tag(false)
                    }
                    .pickerStyle(.segmented)

                    if noCommits {
                        noCommitsRow
                    } else if isNew {
                        newBranchRows
                    } else {
                        existingBranchRows
                    }
                }

                if !noCommits {
                    Section("Dónde trabajar") { whereRows(project) }
                    Section("Primera sesión") {
                        firstSessionChips
                        if let firstSession, firstSession.takesPrompt { firstSessionStart(firstSession) }
                    }
                }

                if let error {
                    Text(error)
                        .foregroundStyle(Theme.danger)
                        .font(HiveFont.secondary)
                        .textSelection(.enabled)
                }
            }
            .formStyle(.grouped)

            HStack(spacing: 10) {
                if busy { ProgressView().controlSize(.small) }
                if !noCommits { preview(project) }
                Spacer(minLength: 8)
                Button("Cancelar", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(mode == .worktree && adoptedWorktree == nil ? "Crear worktree" : (isNew ? "Crear rama" : "Agregar rama")) { submit() }
                    .buttonStyle(.hiveProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit || busy)
            }
            .padding([.horizontal, .bottom], 20)
            .padding(.top, 4)
            .background {
                // En el pedido, Enter baja de renglón: ⌘↩ crea desde ahí, como en «Nueva sesión».
                Button("") { submit() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 500)
        .defaultFocus($nameFocused, true)
        .task { await load() }
        // Validación, carpeta y comando de preparación, con una pausa corta mientras escribís.
        .task(id: refreshKey) { await refreshDerived() }
        .onChange(of: name) { _, value in
            // Los espacios no van en un nombre de rama: pasan a guiones mientras escribís.
            if value.contains(" ") { name = value.replacingOccurrences(of: " ", with: "-") }
        }
        .onChange(of: firstSession) {
            // Los modelos, los esfuerzos y los permisos son de cada agente.
            firstStart = SessionStart(prompt: firstStart.prompt)
        }
        .onChange(of: isNew) { _, value in
            error = nil
            if value { nameFocused = true }
        }
    }

    // MARK: - Filas

    @ViewBuilder private var newBranchRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Nombre", text: $name, prompt: Text("ej. feature/checkout"))
                .focused($nameFocused)
            if let nameError {
                Text(nameError)
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.danger)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        Picker(selection: Binding(get: { base }, set: { base = $0; baseTouched = true })) {
            Section("Locales") {
                ForEach(localBranches, id: \.self) { Text($0).tag($0) }
            }
            if !remoteBranches.isEmpty {
                Section("Remotas") {
                    ForEach(remoteBranches, id: \.self) { Text($0).tag($0) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text("Desde")
                if fetching {
                    ProgressView().controlSize(.mini)
                        .help("Trayendo las ramas remotas…")
                }
            }
        }
    }

    @ViewBuilder private var existingBranchRows: some View {
        if availableExisting.isEmpty && availableRemote.isEmpty {
            Text(loading ? "Cargando ramas…" : "No hay otras ramas para agregar.")
                .foregroundStyle(.secondary)
        } else {
            Picker("Rama", selection: $existing) {
                ForEach(availableExisting, id: \.self) { Text($0).tag($0) }
                if !availableRemote.isEmpty {
                    Section("Remotas") {
                        ForEach(availableRemote, id: \.self) { Text($0).tag($0) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var noCommitsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Este repo todavía no tiene commits", systemImage: "info.circle.fill")
                .foregroundStyle(Theme.info)
                .font(HiveFont.secondary.weight(.semibold))
            Text("Git necesita un primer commit para crear ramas. Podés crear uno vacío y seguir.")
                .font(HiveFont.secondary)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Crear primer commit") { createFirstCommit() }
                .disabled(busy)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private func whereRows(_ project: Project?) -> some View {
        if let adopted = adoptedWorktree, let project {
            Label(samePath(adopted.path, project.path)
                  ? "Esta rama ya está en la carpeta principal."
                  : "Esta rama ya tiene un worktree en \((adopted.path as NSString).abbreviatingWithTildeInPath). Se usa ese.",
                  systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        } else {
            // Segmentado, como «Origen»: así en la tarjeta queda un solo grupo de radios (la carpeta).
            VStack(alignment: .leading, spacing: 6) {
                Picker("Modo", selection: Binding(get: { mode }, set: { storedMode = $0.rawValue })) {
                    Text("Worktree").tag(BranchMode.worktree)
                    Text("Carpeta principal").tag(BranchMode.main)
                }
                .pickerStyle(.segmented)
                Text(Self.modeExplanation(mode))
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if mode == .worktree {
                Picker("Carpeta", selection: Binding(get: { location }, set: { location = $0; locationTouched = true })) {
                    Text(siblingLabel).tag(WorktreeLocation.sibling)
                    Text("En \(nestedFolderName)").tag(WorktreeLocation.nested)
                }
                .pickerStyle(.radioGroup)
                VStack(alignment: .leading, spacing: 3) {
                    // Sin nada para copiar, el interruptor se ve apagado y no se puede tocar.
                    Toggle("Copiar .env, MCP y configuración local",
                           isOn: Binding(get: { copyIgnored && !Self.nothingToCopy(includeFiles) }, set: { copyIgnored = $0 }))
                        .disabled(Self.nothingToCopy(includeFiles))
                    Text(includesCaption)
                        .font(HiveFont.meta)
                        .foregroundStyle(Theme.secondaryText)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(isLaravel ? "Dejar Laravel listo para usar" : "Preparar al crear", isOn: $runSetup)
                    if isLaravel && setupOrigin == .suggested && !setupEdited {
                        Text(herd == nil ? "Composer, clave si falta, storage y assets. MCP heredados para esta rama."
                             : "Sitio propio en Herd, mismo PHP, Composer, storage y assets. MCP para esta rama.")
                            .font(HiveFont.meta).foregroundStyle(.secondary)
                        Text(databaseInUse ? "No ejecuta migraciones; la IA espera a que termine."
                             : "Conserva la conexión del .env. No ejecuta migraciones; la IA espera a que termine.")
                            .font(HiveFont.meta).foregroundStyle(.secondary)
                        if runSetup, let setupURL {
                            Label(setupURL, systemImage: "globe").font(HiveFont.meta).foregroundStyle(Theme.info)
                        }
                        if let databasePreview, copyIgnored {
                            Toggle("Base de datos propia", isOn: $ownDatabase)
                                .disabled(!runSetup)
                                .padding(.top, 4)
                            Text(ownDatabase ? Self.databaseCaption(databasePreview, worktreePath: location == .sibling ? siblingPath : nestedPath)
                                 : String(localized: "Usa la misma base que el proyecto principal: lo que migre esta rama lo ven todas."))
                                .font(HiveFont.meta).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    DisclosureGroup("Comando de preparación", isExpanded: $setupDetails) {
                        TextField("Comando", text: Binding(get: { setupCommand }, set: { setupCommand = $0; setupEdited = true }),
                              prompt: Text("ej. composer install && npm install"), axis: .vertical)
                        .labelsHidden()
                        .lineLimit(1...6)
                        .textFieldStyle(.roundedBorder)
                        .font(HiveFont.mono)
                        .disabled(!runSetup)
                    }
                    if let setupOrigin, !setupEdited {
                        Text(setupOrigin.label)
                            .font(HiveFont.meta)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            }
        }
    }

    private var firstSessionChips: some View {
        let availability = AgentAvailability.shared(for: store)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), alignment: .leading, spacing: 8) {
            SessionChoiceChip(kind: nil, selected: firstSession == nil) { storedFirstSession = "" }
            ForEach(SessionKind.allCases) { kind in
                SessionChoiceChip(kind: kind, selected: firstSession == kind, installed: availability.isInstalled(kind)) {
                    storedFirstSession = kind.rawValue
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Que no quede «no instalado» un agente que instalaste con Hive abierto.
        .onAppear { availability.refreshIfStale() }
    }

    /// El pedido con el que arranca, y plegado, cómo.
    @ViewBuilder private func firstSessionStart(_ kind: SessionKind) -> some View {
        SessionPromptField(prompt: $firstStart.prompt, height: 64)
        DisclosureGroup(isExpanded: $startOptions) {
            SessionOptionRows(kind: kind, start: $firstStart)
        } label: {
            LabeledContent("Modelo, esfuerzo y permisos") {
                if !startOptions { Text(SessionOptionRows.summary(firstStart, kind: kind)).lineLimit(1) }
            }
        }
    }

    /// Nombre final y carpeta, en gris, para ver qué se va a crear antes de crearlo.
    @ViewBuilder private func preview(_ project: Project?) -> some View {
        if !branchName.isEmpty, project != nil {
            let place: String = {
                if adoptedWorktree != nil { return "" }
                if mode == .main { return String(localized: " · carpeta principal") }
                let path = location == .sibling ? siblingPath : nestedPath
                return path.isEmpty ? "" : " · " + (path as NSString).abbreviatingWithTildeInPath
            }()
            Text("\(branchName)\(place)")
                .font(HiveFont.monoMeta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help("\(branchName)\(place)")
        }
    }

    // MARK: - Datos derivados

    private var mode: BranchMode { BranchMode(rawValue: storedMode) ?? .worktree }

    private var firstSession: SessionKind? {
        Self.firstSession(stored: storedFirstSession, missing: AgentAvailability.shared(for: store).missing)
    }

    /// La primera sesión de la rama nueva: la que elegiste la última vez, salvo que su agente no esté
    /// instalado (abriría una sesión que no arranca). Elegirlo queda guardado para cuando lo instales.
    static func firstSession(stored: String, missing: Set<SessionKind>) -> SessionKind? {
        guard let kind = SessionKind(rawValue: stored), !missing.contains(kind) else { return nil }
        return kind
    }

    private var branchName: String {
        isNew ? name.trimmingCharacters(in: .whitespaces) : existingShortName
    }

    /// Si elegiste una remota ("upstream/docs"), el nombre de la rama local ("docs").
    private var existingShortName: String {
        guard !localBranches.contains(existing), remoteBranches.contains(existing), let slash = existing.firstIndex(of: "/") else { return existing }
        return String(existing[existing.index(after: slash)...])
    }

    private var inHive: Set<String> {
        Set(store.project(projectId)?.branches.map(\.name) ?? [])
    }

    private var availableExisting: [String] {
        localBranches.filter { name in
            !inHive.contains(name) || (mode == .worktree && !worktrees.contains { $0.branch == name && !$0.isPrunable })
        }
    }

    /// Ramas remotas sin copia local, con su remoto: con dos remotos se ven las dos y se usa la elegida.
    private var availableRemote: [String] {
        let local = Set(localBranches)
        return remoteBranches.filter { ref in
            guard let slash = ref.firstIndex(of: "/") else { return false }
            let short = String(ref[ref.index(after: slash)...])
            return !local.contains(short) && !inHive.contains(short)
        }
    }

    private var adoptedWorktree: GitWorktree? {
        guard !isNew, !existing.isEmpty, localBranches.contains(existing) else { return nil }
        return worktrees.first { $0.branch == existing && !$0.isPrunable }
    }

    private var canSubmit: Bool {
        !loading && !noCommits && !branchName.isEmpty && !(isNew && base.isEmpty) && !(isNew && nameError != nil)
            && (isNew || availableExisting.contains(existing) || availableRemote.contains(existing))
            && !(firstSession?.takesPrompt == true && firstStart.isPromptTooLong)
    }

    private var refreshKey: String {
        "\(isNew)|\(name)|\(existing)|\(storedMode)|\(location.rawValue)|\(runSetup)|\(herd != nil)|\(ownDatabase)|\(copyIgnored)"
    }

    /// La preparación va a copiar la base: hay copia posible, está pedida y el .env viene del principal.
    private var databaseInUse: Bool { databasePreview != nil && ownDatabase && copyIgnored && runSetup }

    /// «Copia tienda a tienda_checkout: las migraciones de esta rama no tocan las otras.»
    static func databaseCaption(_ database: WorktreeDatabase, worktreePath: String) -> String {
        switch database.kind {
        case .mysql:
            String(localized: "Copia «\(database.source)» a «\(database.target)»: las migraciones de esta rama no tocan las otras. Se borra con el worktree.")
        case .sqlite:
            String(localized: "Copia \((database.source as NSString).lastPathComponent) a la carpeta de la rama: las migraciones de esta rama no tocan las otras.")
        }
    }

    /// Lo que cambia la validación, las rutas y el comando de preparación.
    private var derivationKey: String { "\(isNew)|\(branchName)|\(location.rawValue)|\(ownDatabase)|\(copyIgnored)" }

    /// «ecommerce.worktrees», la carpeta de los worktrees anidados.
    private var nestedFolderName: String {
        let path = nestedPath.isEmpty ? store.project(projectId)?.path ?? "" : (nestedPath as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        return name.hasSuffix(".worktrees") ? name : name + ".worktrees"
    }

    /// URL con la que Herd va a servir el worktree hermano. https solo si la preparación corre `herd secure`.
    private var siblingURL: String? {
        if location == .sibling, runSetup, !setupEdited, let setupURL { return setupURL }
        guard herdServesParent, let herd, !siblingPath.isEmpty else { return nil }
        let host = herd.host(forFolder: (siblingPath as NSString).lastPathComponent)
        let secure = mainHasCert && runSetup && setupCommand.contains("herd secure")
        return "\(secure ? "https" : "http")://\(host)"
    }

    private var siblingLabel: String {
        if let siblingURL { return String(localized: "Junto al proyecto (Herd la sirve en \(siblingURL))") }
        return String(localized: "Junto al proyecto")
    }

    private var includesCaption: String {
        if isLaravel, includeFiles?.isEmpty == true { return String(localized: "Se creará .env desde .env.example si está disponible.") }
        return Self.includesCaption(includeFiles, copy: copyIgnored)
    }

    /// Qué se copia al worktree nuevo, en palabras: «Se copian: .env, auth.json y 2 más».
    static func includesCaption(_ files: [String]?, copy: Bool) -> String {
        guard let files else { return String(localized: "Buscando .env y otros archivos fuera de git…") }
        if files.isEmpty { return String(localized: "No hay .env ni otros archivos fuera de git para copiar.") }
        let found = WorktreeIncludes.summary(files, shown: 3)
        return copy ? String(localized: "Se copian: \(found)") : String(localized: "No se copian (encontré \(found)).")
    }

    /// Ya se buscó y no hay nada para copiar (mientras se busca, el interruptor sigue activo).
    static func nothingToCopy(_ files: [String]?) -> Bool { files?.isEmpty == true }

    /// Debajo de «Worktree | Carpeta principal»: qué quiere decir cada uno.
    static func modeExplanation(_ mode: BranchMode) -> String {
        switch mode {
        case .worktree:
            String(localized: "Una carpeta propia para esta rama: podés tener varias abiertas a la vez sin pisarte.")
        case .main:
            String(localized: "Usa la carpeta del proyecto. Havebee hace git switch a esta rama, y la carpeta principal tiene una sola rama activa a la vez.")
        }
    }

    // MARK: - Carga

    private func load() async {
        guard let project = store.project(projectId) else { return }
        let path = project.path
        let git = store.git
        let home = store.environment.home
        let loaded = await Task.detached(priority: .userInitiated) {
            let herd = HerdSites.parse(configRoot: HerdSites.defaultRoot(home: home))
            return (local: git.localBranches(path), remote: git.remoteBranches(path), trees: git.worktrees(path),
                    defaultRemote: git.defaultRemoteBranch(path), unborn: git.status(path)?.isUnborn == true, herd: herd,
                    servesParent: herd?.servesParent(of: path) == true,
                    mainHasCert: herd?.url(for: path)?.hasPrefix("https://") == true,
                    laravel: LaravelWorktreeSetup.detects(path))
        }.value
        localBranches = loaded.local
        remoteBranches = loaded.remote
        worktrees = loaded.trees
        defaultRemote = loaded.defaultRemote
        noCommits = loaded.unborn
        herd = loaded.herd
        herdServesParent = loaded.servesParent
        mainHasCert = loaded.mainHasCert
        isLaravel = loaded.laravel
        if !locationTouched, loaded.servesParent { location = .sibling }
        base = defaultBase
        if let initialBranch {
            isNew = false
            storedMode = BranchMode.worktree.rawValue
            existing = initialBranch
        } else { existing = availableExisting.first ?? availableRemote.first ?? "" }
        loading = false
        nameFocused = isNew

        // Archivos a copiar y fetch, en segundo plano: la hoja ya se puede usar.
        Task {
            includeFiles = await Task.detached(priority: .utility) { WorktreeIncludes.files(in: path, git: git) }.value
        }
        guard !loaded.unborn else { return }
        fetching = true
        let fetched = await Task.detached(priority: .utility) { () -> (remote: [String], defaultRemote: String?)? in
            guard git.fetch(path, timeout: 10).ok else { return nil }
            return (git.remoteBranches(path), git.defaultRemoteBranch(path))
        }.value
        fetching = false
        if let fetched {
            remoteBranches = fetched.remote
            defaultRemote = fetched.defaultRemote
            if !baseTouched { base = defaultBase }
            if existing.isEmpty { existing = availableExisting.first ?? availableRemote.first ?? "" }
        }
    }

    /// origin/<rama por defecto> si existe; si no, la rama de la carpeta principal.
    private var defaultBase: String {
        if let defaultRemote, remoteBranches.contains(defaultRemote) { return defaultRemote }
        let head = store.mainHeads[projectId] ?? ""
        return localBranches.contains(head) ? head : (localBranches.first ?? "")
    }

    /// Valida el nombre y calcula las carpetas y el comando de preparación (fuera del hilo principal).
    private func refreshDerived(debounce: Bool = true) async {
        if debounce { try? await Task.sleep(nanoseconds: 250_000_000) }
        guard !Task.isCancelled, let project = store.project(projectId) else { return }
        let key = derivationKey
        let candidate = branchName
        let git = store.git
        let projectPath = project.path
        let localSet = Set(localBranches)
        let hive = inHive
        let checkName = isNew && !candidate.isEmpty
        let currentLocation = location
        let hasCert = ProjectScripts.securesWorktree(location: currentLocation, herdServesParent: herdServesParent, mainHasCert: mainHasCert)
        let herd = herd
        let wantsDatabase = ownDatabase && copyIgnored
        let derived = await Task.detached(priority: .userInitiated) { () -> (error: String?, sibling: String, nested: String, setup: ProjectScripts.Script?, url: String?, database: WorktreeDatabase?) in
            var error: String?
            if checkName {
                if hive.contains(candidate) {
                    error = BranchError.alreadyInHive(candidate).errorDescription
                } else if localSet.contains(candidate) {
                    error = BranchError.alreadyExists(candidate).errorDescription
                } else if !git.isValidBranchName(candidate, in: projectPath) {
                    error = BranchError.invalidName(candidate).errorDescription
                }
            }
            let forPath = candidate.isEmpty ? String(localized: "rama") : candidate
            let sibling = GitParsing.worktreePath(for: forPath, projectPath: projectPath, style: .sibling)
            let nested = GitParsing.worktreePath(for: forPath, projectPath: projectPath, style: .nested)
            let folder = ((currentLocation == .sibling ? sibling : nested) as NSString).lastPathComponent
            var setup = ProjectScripts.resolve(projectPath: projectPath, folder: folder, mainHasCert: hasCert).setup
            var url: String?
            var database: WorktreeDatabase?
            if setup?.origin == .suggested, LaravelWorktreeSetup.detects(projectPath) {
                let worktreePath = currentLocation == .sibling ? sibling : nested
                let plan = LaravelWorktreeSetup.make(projectPath: projectPath, worktreePath: worktreePath, herd: herd, ownDatabase: wantsDatabase)
                setup = .init(command: plan.command, origin: .suggested)
                url = plan.url
                database = LaravelWorktreeSetup.readFile((projectPath as NSString).appendingPathComponent(".env")).flatMap {
                    WorktreeDatabase.plan(env: $0, projectPath: projectPath, worktreePath: worktreePath)
                }
            }
            return (error, sibling, nested, setup, url, database)
        }.value
        guard !Task.isCancelled else { return }
        nameError = derived.error
        siblingPath = derived.sibling
        nestedPath = derived.nested
        if !setupEdited {
            setupCommand = derived.setup?.command ?? ""
            setupOrigin = derived.setup?.origin
            setupURL = derived.url
        }
        databasePreview = derived.database
        derivedKey = key
    }

    // MARK: - Acciones

    private func submit() {
        guard canSubmit, !busy else { return }
        error = nil
        busy = true
        Task {
            // Enter apenas después de escribir: la carpeta, APP_URL y el `herd secure <carpeta>` todavía
            // eran los del nombre anterior. Se recalculan con el nombre final antes de crear nada.
            if derivedKey != derivationKey {
                await refreshDerived(debounce: false)
                if isNew && nameError != nil {
                    busy = false
                    return
                }
            }
            let remoteRef = !isNew && !localBranches.contains(existing) && remoteBranches.contains(existing) ? existing : nil
            let setup = setupCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            let worktree = mode == .worktree && adoptedWorktree == nil
            let request = NewBranchRequest(
                projectId: projectId, name: branchName, isNew: isNew, base: base, mode: mode, firstSession: firstSession,
                firstStart: firstSession?.takesPrompt == true ? firstStart.cleaned : nil, remoteRef: remoteRef, location: location, copyIgnored: worktree && copyIgnored,
                envAppURL: worktree && location == .sibling ? siblingURL : nil,
                setupCommand: worktree && runSetup && !setup.isEmpty ? setup : nil,
                automaticLaravelSetup: worktree && runSetup && isLaravel && setupOrigin == .suggested && !setupEdited,
                herd: herd, ownDatabase: databaseInUse)
            let failure = await store.createBranch(request)
            busy = false
            if let failure { error = failure } else { dismiss() }
        }
    }

    private func createFirstCommit() {
        guard let project = store.project(projectId) else { return }
        let git = store.git
        let path = project.path
        busy = true
        error = nil
        Task {
            let r = await Task.detached { git.commitAllowEmpty(message: String(localized: "Primer commit"), in: path) }.value
            busy = false
            if r.ok {
                store.refreshGit()
                await load()
            } else {
                error = r.errorMessage
            }
        }
    }
}

/// Chip para elegir el agente de una sesión nueva, con su logo original.
struct SessionChoiceChip: View {
    let kind: SessionKind?
    let selected: Bool
    /// Sin instalar se ve apagado y no se puede elegir (como en «Nueva sesión de…»).
    var installed = true
    /// Para qué es, en la ayuda.
    var purpose: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let kind {
                    AgentLogo(kind: kind, size: 14)
                } else {
                    Image(systemName: "nosign")
                        .font(HiveFont.meta.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 14)
                }
                Text(kind?.defaultName ?? String(localized: "Ninguna"))
                    .font(HiveFont.secondary.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(selected ? Theme.accentFill.opacity(0.25) : Color.primary.opacity(hovering ? 0.08 : 0.04), in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Theme.accent.opacity(0.8) : Color.primary.opacity(0.1)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(installed ? 1 : 0.45)
        .disabled(!installed)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var help: String {
        guard let kind else { return String(localized: "Sin sesión: solo crear la rama") }
        return installed ? purpose ?? String(localized: "Abrir una sesión de \(kind.label) al crear la rama")
            : String(localized: "\(kind.label) no está instalado. Instalalo desde la terminal: \(kind.installHint)")
    }
}
