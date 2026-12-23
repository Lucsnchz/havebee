import HiveCore
import SwiftUI

/// Lo que se dice del trabajo de noche, en palabras.
struct NightTexts {
    let night: NightShift
    let errands: ErrandTexts

    init(night: NightShift, now: Date, calendar: Calendar) {
        self.night = night
        errands = ErrandTexts(now: now, calendar: calendar)
    }

    /// «Lo de anoche» recién al otro día: antes es lo de hoy.
    var title: String {
        guard !night.isOn, let ended = night.endedAt, let started = night.startedAt, night.errands.contains(where: { $0.phase != .waiting }) else {
            return String(localized: "Trabajo de noche")
        }
        let isMorning = !errands.calendar.isDate(started, inSameDayAs: errands.now) && errands.now.timeIntervalSince(ended) < 24 * 3600
        return isMorning ? String(localized: "Lo de anoche") : String(localized: "Trabajo de noche")
    }

    var status: String {
        let waiting = night.waiting.count
        guard night.isOn else {
            if night.errands.isEmpty { return String(localized: "No hay tareas en la lista.") }
            if waiting == night.errands.count { return waiting == 1 ? String(localized: "1 tarea lista para empezar") : String(localized: "\(waiting) tareas listas para empezar") }
            return ([ErrandSummary(night.errands).text + "."] + [ending].compactMap(\.self)).joined(separator: " ")
        }
        if let index = night.errands.firstIndex(where: \.isBusy) {
            return String(localized: "Haciendo la \(index + 1) de \(night.errands.count)", comment: "Haciendo la 2 de 5 (tareas)")
        }
        return switch night.hold {
        case .battery: String(localized: "En espera: enchufá la Mac para que empiece.")
        case .limit(let until?): String(localized: "En espera por el límite de uso: sigue \(errands.moment(until)).", comment: "sigue hoy 4:00")
        case .limit(nil): String(localized: "En espera por el límite de uso: sigue cuando se libere.")
        case nil: String(localized: "Empezando…")
        }
    }

    /// Por qué no hizo todas.
    var ending: String? {
        switch night.ending {
        case .weeklyCap: String(localized: "No empezó más porque llegaste al \(night.settings.weeklyCap) % del límite semanal.")
        case .limit: String(localized: "No empezó más porque llegaste al límite de uso.")
        case .unavailable: String(localized: "No encontré las IAs de las que faltan.")
        case nil: nil
        }
    }

    /// Con las que no dicen cuánto se usó, el tope semanal no puede frenar nada.
    func withoutCap(_ budget: (SessionKind) -> NightShift.Budget) -> String? {
        let kinds = Errand.agents.filter { kind in night.waiting.contains { $0.kind == kind } && budget(kind).weekly == nil }
        guard !kinds.isEmpty else { return nil }
        return String(localized: "No sé cuánto usaste de \(NameList.text(kinds.map(\.defaultName), quoted: false)). Mientras no lo sepa, sus tareas empiezan igual.", comment: "Límite semanal; Claude y Codex")
    }

    /// «Usó el 12 % del límite semanal de Claude y el 5 % del de Codex.»
    var usage: String? {
        let used = Errand.agents.compactMap { kind -> String? in
            guard let before = night.weeklyBefore[kind], let after = night.weeklyNow[kind], after - before >= 1 else { return nil }
            return String(localized: "\(Int((after - before).rounded())) % de \(kind.defaultName)", comment: "12 % de Claude (del límite semanal)")
        }
        return used.isEmpty ? nil : String(localized: "Límite semanal usado: \(used.joined(separator: ", ")).")
    }
}

/// Lo que se dice de un encargo, sea de la lista de noche o de una carrera.
struct ErrandTexts {
    let now: Date
    let calendar: Calendar

    /// Cómo va una, debajo de su nombre.
    func detail(_ errand: Errand, doing: String? = nil) -> String {
        switch errand.phase {
        case .waiting: String(localized: "Sin empezar")
        case .preparing: String(localized: "Creando su rama…")
        case .launching: String(localized: "Abriendo \(errand.kind.defaultName)…")
        case .working: doing ?? String(localized: "Trabajando")
        case .stopping: String(localized: "Frenando: pasó el tiempo máximo")
        case .retrying: errand.until.map { String(localized: "Se cortó. Reintenta \(moment($0)).", comment: "Reintenta hoy 4:00") } ?? String(localized: "Se cortó")
        case .paused: errand.until.map { String(localized: "En pausa por el límite de uso: sigue \(moment($0)).", comment: "sigue hoy 4:00") }
            ?? String(localized: "En pausa por el límite de uso")
        case .permission: errand.note ?? String(localized: "Pide permiso")
        case .question: errand.note ?? String(localized: "Te preguntó algo")
        case .done: ([String(localized: "Listo")] + results(errand)).joined(separator: " · ")
        case .tooLong: ([String(localized: "Pasó el tiempo máximo y la frené")] + results(errand)).joined(separator: " · ")
        case .failed: errand.note ?? String(localized: "No terminó")
        }
    }

    func results(_ errand: Errand) -> [String] {
        var parts: [String] = []
        if let changes = errand.changes { parts.append(Self.text(changes)) }
        if errand.worked >= 1 { parts.append(Self.duration(errand.worked)) }
        if let review = errand.review { parts.append(review.text) }
        return parts
    }

    /// «6 archivos, +120 −30».
    static func text(_ count: BranchChanges.Count) -> String {
        switch count.files {
        case 0: String(localized: "sin cambios")
        case 1: String(localized: "1 archivo, +\(count.added) −\(count.removed)")
        default: String(localized: "\(count.files) archivos, +\(count.added) −\(count.removed)")
        }
    }

    /// «40 s», «14 min», «1 h 5 min».
    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return String(localized: "\(Int(seconds)) s") }
        let minutes = Int(seconds / 60)
        return minutes < 60 ? String(localized: "\(minutes) min") : String(localized: "\(minutes / 60) h \(minutes % 60) min")
    }

    func moment(_ date: Date) -> String { UsageReader.moment(date, now: now, calendar: calendar) }
}

extension Errand {
    var glyph: StatusGlyph {
        switch phase {
        case .waiting: .idle
        case .preparing, .launching, .working, .stopping, .retrying: .working
        case .paused: .paused
        case .permission: .attention
        case .question: .pending
        case .done: .seen
        case .tooLong: .exited
        case .failed: .failed
        }
    }
}

/// Un encargo en una línea: cómo va, qué es y qué se puede hacer con él.
struct ErrandRow: View {
    @Environment(AppStore.self) private var store
    let errand: Errand
    let texts: ErrandTexts
    /// Qué decir en lugar del pedido y del proyecto (en una carrera son los mismos para todas).
    var title: String?
    var place: String?
    /// En la hoja también se cambia y se saca.
    var edit: (() -> Void)?

    var body: some View {
        let project = store.project(errand.projectId)
        let place = place ?? [project?.name ?? String(localized: "Proyecto quitado"), errand.kind.defaultName].joined(separator: " · ")
        let hasSession = errand.sessionId.map { store.sessionContext($0) != nil } ?? false
        HStack(spacing: 10) {
            Group {
                if errand.phase == .done {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                } else {
                    StatusGlyphView(glyph: errand.glyph, size: 11)
                }
            }
            .frame(width: 16)
            AgentLogo(kind: errand.kind, size: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title ?? errand.title)
                        .font(HiveFont.name)
                        .lineLimit(1)
                    Text(place)
                        .font(HiveFont.meta)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
                Text(texts.detail(errand, doing: errand.sessionId.flatMap { store.runtimes[$0]?.doing }))
                    .font(HiveFont.secondary)
                    .foregroundStyle(errand.phase == .failed ? Theme.danger : errand.needsYou ? Color.primary : Theme.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if errand.baseCommit != nil, errand.changes?.files != 0, !errand.isBusy {
                    Button("Ver cambios") { store.showChanges(of: errand) }
                }
                if hasSession {
                    Button(errand.needsYou ? "Contestar" : "Abrir") { store.openErrand(errand) }
                }
                if errand.phase == .waiting, let edit { Button("Cambiar", action: edit) }
                if edit != nil, errand.canStop {
                    Button("Frenar") { store.stopErrand(errand.id) }
                        .help("Frenarla y seguir con la próxima. Su rama y su conversación quedan.")
                } else if edit != nil {
                    Button("Sacar") { store.removeErrand(errand.id) }
                        .help(errand.branchName == nil ? "Sacarla de la lista" : "Sacarla de la lista. Su rama y su sesión quedan.")
                }
            }
            .controlSize(.small)
            .fixedSize()
        }
        .help(errand.start.prompt ?? "")
    }
}

/// El trabajo de noche en el Inicio: qué está haciendo o, a la mañana, qué hizo.
struct NightPanel: View {
    @Environment(AppStore.self) private var store
    @Environment(\.hiveNow) private var fixedNow
    /// Más que esto se ve en la lista.
    static let maxRows = 6

    var body: some View {
        let night = store.night
        let texts = NightTexts(night: night, now: fixedNow ?? store.environment.now(), calendar: store.environment.calendar)
        let shown = night.errands.contains { $0.phase != .waiting } ? Array(night.errands.sorted { Self.order($0) < Self.order($1) }.prefix(Self.maxRows)) : []
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "moon.stars")
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                Text(texts.title).font(HiveFont.heading)
                Text(texts.status)
                    .font(HiveFont.secondary)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    if !night.isOn, night.errands.contains(where: \.isOver) {
                        Button("Limpiar") { store.clearFinishedErrands() }
                            .help("Sacar de la lista las que terminaron. Sus ramas y sesiones quedan.")
                    }
                    Button("Ver la lista") { store.showsNight = true }
                    NightSwitch()
                }
                .controlSize(.small)
                .fixedSize()
            }
            if !shown.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(shown) { ErrandRow(errand: $0, texts: texts.errands) }
                }
                if night.errands.count > shown.count {
                    Text(night.errands.count - shown.count == 1 ? "Hay 1 más en la lista." : "Hay \(night.errands.count - shown.count) más en la lista.")
                        .font(HiveFont.meta)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            if !night.isOn, let usage = texts.usage {
                Text(usage)
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hiveCard()
    }

    /// Primero lo que te espera, después lo que está pasando y al final lo que ya está o no empezó.
    private static func order(_ errand: Errand) -> Int {
        if errand.needsYou { return 0 }
        if errand.isBusy { return 1 }
        return switch errand.phase {
        case .failed, .tooLong: 2
        case .paused: 3
        case .done: 4
        default: 5
        }
    }
}

/// «Empezar» o «Pausar».
private struct NightSwitch: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let night = store.night
        if night.isOn {
            Button("Pausar") { store.pauseNight() }
                .help("No empieza más tareas. La que está en curso sigue.")
        } else if !night.waiting.isEmpty {
            Button(night.errands.contains { $0.phase != .waiting } ? "Seguir con las que faltan" : "Empezar") { store.beginNight() }
                .buttonStyle(.hiveProminent)
                .help("Las hace de a una, cada una en su propia rama. Gasta de tu límite.")
        }
    }
}

/// La lista: agregar, ordenar, empezar.
struct NightSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.hiveNow) private var fixedNow
    /// La que estás escribiendo o cambiando.
    @State private var editing: Errand?
    @State private var showsOptions: Bool
    @State private var untrusted: [FolderTrustNotice.Pair] = []

    init(editing: Errand? = nil, showsOptions: Bool = false) {
        _editing = State(initialValue: editing)
        _showsOptions = State(initialValue: showsOptions)
    }

    var body: some View {
        Group {
            if let editing {
                ErrandForm(errand: editing, isNew: !store.night.errands.contains { $0.id == editing.id }) { self.editing = nil }
            } else {
                list
            }
        }
        .frame(width: 640)
    }

    private var list: some View {
        let night = store.night
        let texts = NightTexts(night: night, now: fixedNow ?? store.environment.now(), calendar: store.environment.calendar)
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(texts.title).font(HiveFont.title)
                Text("Dejá tareas escritas y las IAs las hacen de a una, cada una en su propia copia del proyecto. Havebee no sube código, no junta ramas ni borra nada.")
                    .font(HiveFont.secondary)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if night.errands.isEmpty {
                emptyState
            } else {
                Text(texts.status).font(HiveFont.body)
                List {
                    ForEach(night.errands) { errand in
                        ErrandRow(errand: errand, texts: texts.errands) { editing = errand }
                            .padding(.vertical, 4)
                            .contextMenu { menu(errand) }
                    }
                    .onMove { store.moveErrands(from: $0, to: $1) }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: HiveCard.rowRadius, style: .continuous))
                .frame(height: min(CGFloat(night.errands.count) * 49 + 24, 320))
            }
            if !untrusted.isEmpty { FolderTrustNotice(pairs: untrusted, namesProject: true) }
            options
            Label("Un comando que corra una IA puede tocar cosas de afuera de su copia, como tu base de datos local. Dejá la Mac enchufada: con la tapa cerrada y sin monitor, se duerme igual.",
                  systemImage: "info.circle")
                .font(HiveFont.meta)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Agregar tarea…") { editing = store.newErrand() }
                    .disabled(store.repoProjects.isEmpty)
                Spacer(minLength: 8)
                Button("Cerrar") { store.showsNight = false }
                    .keyboardShortcut(.cancelAction)
                NightSwitch()
            }
        }
        .padding(20)
        .findsUntrusted(FolderTrustNotice.pairs(night.waiting, store: store), store: store, into: $untrusted)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Todavía no hay tareas.").font(HiveFont.heading)
            Text(store.repoProjects.isEmpty ? "Primero agregá un proyecto a Havebee." : "Por ejemplo: «Agregá pruebas al carrito» o «Actualizá las dependencias y arreglá lo que se rompa».")
                .font(HiveFont.secondary)
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: HiveCard.rowRadius, style: .continuous))
    }

    @ViewBuilder private func menu(_ errand: Errand) -> some View {
        if errand.phase == .waiting {
            Button("Cambiar…") { editing = errand }
            let waiting = store.night.waiting.map(\.id)
            if let index = waiting.firstIndex(of: errand.id) {
                Button("Subir") { store.moveErrand(errand.id, to: waiting[index - 1]) }.disabled(index == 0)
                Button("Bajar") { store.moveErrand(errand.id, to: waiting[index + 1]) }.disabled(index == waiting.count - 1)
            }
        }
        if let branch = store.errandBranch(errand), !errand.isBusy {
            Button("Quitar su rama…") {
                store.closeErrandSheets { store.requestRemoval(.branch(branch.id)) }
            }
        }
    }

    private var options: some View {
        @Bindable var store = store
        let now = fixedNow ?? store.environment.now()
        return VStack(alignment: .leading, spacing: 10) {
            DisclosureHeader(title: String(localized: "Límites"), expanded: $showsOptions, fillsWidth: false)
            if showsOptions {
                VStack(alignment: .leading, spacing: 8) {
                    Stepper(value: $store.night.settings.weeklyCap, in: 10...100, step: 5) {
                        Text("No empezar más tareas al llegar al \(store.night.settings.weeklyCap) % del límite semanal")
                    }
                    if let text = NightTexts(night: store.night, now: now, calendar: store.environment.calendar).withoutCap({ store.nightBudget($0, now: now) }) {
                        Text(text)
                            .font(HiveFont.meta)
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Stepper(value: $store.night.settings.maxHours, in: 1...8) {
                        Text(store.night.settings.maxHours == 1 ? "Frenar una tarea si trabaja más de 1 hora" : "Frenar una tarea si trabaja más de \(store.night.settings.maxHours) horas")
                    }
                    Toggle("Si una IA llega al límite, hacer las que faltan con otra", isOn: $store.night.settings.switchesAgent)
                }
                .padding(.leading, 18)
                .onChange(of: store.night.settings) { store.saveNight() }
            }
        }
        .font(HiveFont.body)
    }
}

/// Escribir o cambiar una tarea.
private struct ErrandForm: View {
    @Environment(AppStore.self) private var store
    @State var errand: Errand
    let isNew: Bool
    let close: () -> Void
    @State private var branches: [String] = []
    /// Empezó mientras la cambiabas.
    @State private var hasStarted = false
    @State private var untrusted: [FolderTrustNotice.Pair] = []

    var body: some View {
        let availability = AgentAvailability.shared(for: store)
        VStack(spacing: 0) {
            SheetTitle(isNew ? String(localized: "Nueva tarea") : String(localized: "Cambiar la tarea"))
            Form {
                Section("Pedido") {
                    SessionPromptField(prompt: $errand.start.prompt, height: 120, placeholder: String(localized: "Qué querés que haga."), takesFocus: true)
                }
                Section {
                    Picker("Proyecto", selection: $errand.projectId) {
                        ForEach(store.repoProjects) { Text($0.name).tag($0.id) }
                    }
                    Picker("Sale de", selection: $errand.base) {
                        Text("La rama principal").tag(String?.none)
                        if !branches.isEmpty { Divider() }
                        ForEach(branches, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    HStack(spacing: 8) {
                        ForEach(Errand.agents) { option in
                            SessionChoiceChip(kind: option, selected: errand.kind == option, installed: availability.isInstalled(option),
                                              purpose: String(localized: "Usar \(option.label)")) { errand.kind = option }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !untrusted.isEmpty { FolderTrustNotice(pairs: untrusted) }
                }
                Section("Opciones") {
                    SessionOptionRows(kind: errand.kind, start: $errand.start)
                    Text("Si pide permiso o te pregunta algo, la tarea queda esperándote y sigue la próxima.")
                        .font(HiveFont.meta)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .formStyle(.grouped)
            if hasStarted {
                Label("Esta tarea ya empezó, con lo que decía antes. Podés agregar lo que escribiste como otra tarea.", systemImage: "exclamationmark.triangle")
                    .font(HiveFont.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }
            HStack(spacing: 10) {
                Text(isNew || hasStarted ? "⌘↩ para agregarla" : "⌘↩ para guardar")
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 8)
                Button("Cancelar", role: .cancel, action: close)
                    .keyboardShortcut(.cancelAction)
                Button(isNew || hasStarted ? "Agregar" : "Guardar") { save() }
                    .buttonStyle(.hiveProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSave)
            }
            .padding([.horizontal, .bottom], 20)
            .padding(.top, 4)
        }
        .onAppear { availability.refreshIfStale() }
        .onChange(of: errand.kind) {
            // Los modelos y los esfuerzos son de cada una.
            errand.start = SessionStart(prompt: errand.start.prompt, permissions: errand.start.permissions == nil ? nil : .auto)
        }
        .onChange(of: errand.projectId) { errand.base = nil }
        .findsUntrusted(FolderTrustNotice.pairs([errand], store: store), store: store, into: $untrusted)
        .task(id: errand.projectId) {
            guard let path = store.project(errand.projectId)?.path else { return }
            let git = store.git
            let found = await Task.detached { git.localBranches(path) }.value
            if !Task.isCancelled { branches = found }
        }
    }

    private var canSave: Bool {
        errand.start.cleaned?.prompt != nil && !errand.start.isPromptTooLong && AgentAvailability.shared(for: store).isInstalled(errand.kind)
    }

    private func save() {
        guard canSave else { return }
        if isNew {
            store.addErrand(errand)
        } else if hasStarted {
            store.addErrand(Errand(projectId: errand.projectId, kind: errand.kind, start: errand.start, base: errand.base))
        } else if !store.updateErrand(errand) {
            hasStarted = true
            return
        }
        close()
    }
}
