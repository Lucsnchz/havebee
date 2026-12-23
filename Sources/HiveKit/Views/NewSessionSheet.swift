import HiveCore
import SwiftUI

/// «Nueva sesión con un pedido…»: el agente arranca con la tarea ya escrita y las opciones que elijas. El +
/// y ⌘T siguen abriendo una sesión vacía sin preguntar. También es la de «Pedir segunda opinión», con el
/// agente y los permisos ya puestos.
struct NewSessionSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let target: NewSessionTarget
    @State private var kind: SessionKind
    @State private var start: SessionStart
    /// Crear la sesión espera a que se cierre la hoja: en una rama inactiva abre otro diálogo (el del checkout).
    @State private var afterDismiss: (() -> Void)?

    init(target: NewSessionTarget) {
        self.target = target
        _kind = State(initialValue: target.kind)
        _start = State(initialValue: target.start)
    }

    var body: some View {
        let availability = AgentAvailability.shared(for: store)
        VStack(spacing: 0) {
            SheetTitle(title)
            Form {
                Section {
                    if isSecondOpinion {
                        Label {
                            Text(availability.isInstalled(kind)
                                 ? "\(kind.defaultName) lee esa charla en una sesión aparte. «\(reviewedName)» sigue como está."
                                 : "\(kind.label) no está instalado.")
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            AgentLogo(kind: kind, size: 18)
                        }
                        .font(HiveFont.body)
                    } else {
                        HStack(spacing: 8) {
                            ForEach(SessionKind.allCases.filter(\.takesPrompt)) { option in
                                SessionChoiceChip(kind: option, selected: kind == option, installed: availability.isInstalled(option),
                                                  purpose: String(localized: "Usar \(option.label)")) { kind = option }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Section("Pedido") {
                    SessionPromptField(prompt: $start.prompt, height: 120, takesFocus: true)
                }
                Section("Opciones") {
                    SessionOptionRows(kind: kind, start: $start, locksPermissions: isSecondOpinion)
                }
            }
            .formStyle(.grouped)

            HStack(spacing: 10) {
                Text(isSecondOpinion ? "⌘↩ para pedirla" : "⌘↩ para crear")
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 8)
                Button("Cancelar", role: .cancel) {
                    store.cancelSession(from: target, start: start)
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(isSecondOpinion ? "Pedir opinión" : "Crear sesión") { submit() }
                    .buttonStyle(.hiveProminent)
                    // Enter baja de renglón en el pedido: un pedido a medio escribir no se manda solo.
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Crear la sesión (⌘↩)")
                    .disabled(!canSubmit)
            }
            .padding([.horizontal, .bottom], 20)
            .padding(.top, 4)
        }
        .frame(width: 500)
        .onAppear { availability.refreshIfStale() }
        .onChange(of: availability.missing, initial: true) { _, missing in
            // El de la sesión abierta puede no estar instalado: se ofrece el primero que sí.
            if !isSecondOpinion, missing.contains(kind), let first = SessionKind.allCases.first(where: { $0.takesPrompt && !missing.contains($0) }) {
                kind = first
            }
        }
        .onChange(of: kind) {
            // Los modelos, los esfuerzos y los permisos son de cada agente.
            start = SessionStart(prompt: start.prompt)
        }
        .onDisappear { afterDismiss?() }
    }

    private var isSecondOpinion: Bool { target.start.secondOpinionOf != nil }

    private var reviewedName: String {
        target.start.secondOpinionOf.flatMap { store.sessionContext($0)?.session.name } ?? String(localized: "La otra sesión")
    }

    private var title: String {
        if isSecondOpinion { return String(localized: "Segunda opinión de \(kind.defaultName) sobre «\(reviewedName)»") }
        guard let ctx = store.branchContext(target.branchId) else { return String(localized: "Nueva sesión") }
        return ctx.project.isScratch ? String(localized: "Nueva sesión en tu carpeta personal") : String(localized: "Nueva sesión en \(ctx.project.name) › \(ctx.branch.name)")
    }

    private var canSubmit: Bool {
        AgentAvailability.shared(for: store).isInstalled(kind) && !start.isPromptTooLong
    }

    private func submit() {
        guard canSubmit else { return }
        let (kind, start) = (kind, start.cleaned)
        afterDismiss = { [store, target] in store.createSession(from: target, kind: kind, start: start) }
        dismiss()
    }
}

/// El pedido con el que arranca una sesión, en «Nueva sesión» y en «Nueva rama».
struct SessionPromptField: View {
    @Binding var prompt: String?
    let height: CGFloat
    var placeholder = String(localized: "Qué querés que haga. Si lo dejás vacío, te espera.")
    var takesFocus = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                MCPPlainTextEditor(text: Binding(get: { prompt ?? "" }, set: { prompt = $0.isEmpty ? nil : $0 }),
                                   font: .systemFont(ofSize: HiveFont.Size.body), label: String(localized: "Pedido"), takesFocus: takesFocus)
                if prompt == nil {
                    Text(placeholder)
                        .font(HiveFont.body)
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: height)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
            // Va en los argumentos del agente, y esos los lee cualquiera con `ps`.
            .help("No pongas claves acá: otros programas de esta Mac pueden ver el pedido")
            if SessionStart(prompt: prompt).isPromptTooLong {
                Text("Es muy largo para mandarlo al arrancar. Guardalo en un archivo y pedile que lo lea.")
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.danger)
            }
        }
    }
}

/// Modelo, esfuerzo y permisos de una sesión nueva: lo que admite cada agente, con «Como siempre» en todo.
struct SessionOptionRows: View {
    @Environment(AppStore.self) private var store
    let kind: SessionKind
    @Binding var start: SessionStart
    /// Los permisos se muestran, pero no se eligen (una segunda opinión va siempre en solo lectura).
    var locksPermissions = false
    @State private var models: [AgentModel] = []

    var body: some View {
        // De un agente a otro cambian las listas: los selectores arrancan de cero.
        Group {
            SessionOptionPicker(title: String(localized: "Modelo"), example: String(localized: "Nombre del modelo"), value: $start.model,
                                options: models.map { ($0.id, $0.name) })
            SessionOptionPicker(title: String(localized: "Esfuerzo"), example: String(localized: "Nombre del esfuerzo"), value: $start.effort,
                                options: AgentCatalog.efforts(of: start.model, in: models).map { ($0, AgentCatalog.effortLabel($0)) })
        }
        .id(kind)
        VStack(alignment: .leading, spacing: 4) {
            if locksPermissions {
                LabeledContent("Permisos", value: String(localized: "Solo lectura"))
            } else {
                Picker("Permisos", selection: $start.permissions) {
                    Text(Self.usual).tag(AgentPermissions?.none)
                    Divider()
                    ForEach(AgentPermissions.offered(by: kind), id: \.self) { Text($0.label(for: kind)).tag(Optional($0)) }
                }
            }
            if let explanation = start.explanation(for: kind) {
                Text(explanation)
                    .font(HiveFont.meta)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: start.model) { old, new in
            // Un esfuerzo que el modelo nuevo no tiene.
            guard let effort = start.effort, AgentCatalog.efforts(of: old, in: models).contains(effort) else { return }
            if !AgentCatalog.efforts(of: new, in: models).contains(effort) { start.effort = nil }
        }
        .task(id: kind) {
            let (kind, agents) = (kind, store.environment.agents)
            let found = await Task.detached(priority: .userInitiated) { AgentCatalog.models(for: kind, agents: agents) }.value
            if !Task.isCancelled { models = found }
        }
    }

    static let usual = String(localized: "Como siempre")

    /// Lo elegido, para cuando las opciones están plegadas.
    static func summary(_ start: SessionStart, kind: SessionKind) -> String {
        let chosen = [start.model, start.effort.map { String(localized: "esfuerzo \(AgentCatalog.effortLabel($0).lowercased())") },
                      start.permissions?.label(for: kind)].compactMap(\.self)
        return chosen.isEmpty ? usual : chosen.joined(separator: " · ")
    }
}

/// Un selector con «Como siempre», las opciones conocidas y «Otro…» para escribir una que no esté.
struct SessionOptionPicker: View {
    let title: String
    let example: String
    @Binding var value: String?
    let options: [(value: String, label: String)]
    /// Cómo se llama no elegir nada.
    var none = SessionOptionRows.usual
    @State private var writing = false

    private enum Choice: Hashable { case usual, listed(String), other }

    var body: some View {
        Picker(title, selection: Binding(get: { choice }, set: choose)) {
            Text(none).tag(Choice.usual)
            Divider()
            ForEach(options, id: \.value) { Text($0.label).tag(Choice.listed($0.value)) }
            if !options.isEmpty { Divider() }
            Text("Otro…").tag(Choice.other)
        }
        if choice == .other {
            TextField(example, text: Binding(get: { value ?? "" }, set: { value = $0.isEmpty ? nil : $0 }))
        }
    }

    private var choice: Choice {
        if writing { return .other }
        guard let value else { return .usual }
        return options.contains { $0.value == value } ? .listed(value) : .other
    }

    private func choose(_ choice: Choice) {
        writing = choice == .other
        value = if case .listed(let option) = choice { option } else { nil }
    }
}
