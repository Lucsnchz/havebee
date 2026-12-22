import AppKit
import HiveCore
import SwiftUI

/// Ajustes › Cuenta: entrar, aprobar esta computadora, las demás, el kit y borrar la cuenta.
struct SettingsAccountPane: View {
    let account: AccountModel
    @Environment(\.hiveNow) private var fixedNow

    var body: some View {
        Form {
            if let notice = account.notice {
                Section {
                    Label(notice, systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
            switch account.phase {
            case .loading:
                Section { ProgressView().frame(maxWidth: .infinity) }
            case .signedOut:
                AccountSignInSection(account: account)
            case .awaitingCode(let email):
                AccountCodeSection(account: account, email: email)
            case .awaitingApproval(let code, let expired):
                AccountApprovalSections(account: account, code: code, expired: expired)
            case .ready:
                AccountReadySections(account: account, now: fixedNow ?? Date())
            }
            if let error = account.error {
                Section {
                    Label {
                        Text(error)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(account.busy)
        .onAppear { account.startWatching() }
        .onDisappear { account.stopWatching() }
        .sheet(isPresented: Binding(get: { account.kit != nil }, set: { if !$0 { account.dismissKit() } })) {
            if let kit = account.kit { RecoveryKitSheet(account: account, kit: kit) }
        }
    }
}

// MARK: - Entrar

private struct AccountSignInSection: View {
    let account: AccountModel
    @State private var email = ""

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "lock.icloud")
                    .font(HiveIcon.hero)
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tu cuenta de Havebee").font(HiveFont.heading)
                    Text("Guardá tus proyectos, el historial y las conversaciones de los agentes, y seguí en otra computadora. Todo sale cifrado de esta Mac: nadie más puede leerlo, ni siquiera Havebee.")
                        .font(HiveFont.secondary)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
            HStack {
                TextField("Mail", text: $email, prompt: Text(verbatim: String(localized: "nombre@ejemplo.com")))
                    .textContentType(.emailAddress)
                    .onSubmit(send)
                Button("Seguir", action: send)
                    .buttonStyle(.hiveProminent)
                    .disabled(email.isEmpty)
            }
        } footer: {
            SettingsFooter(String(localized: "Si ya tenés cuenta, entrá con el mismo mail. No hay contraseña: te mando un código."))
        }
    }

    private func send() {
        Task { await account.sendCode(to: email) }
    }
}

private struct AccountCodeSection: View {
    let account: AccountModel
    let email: String
    @State private var code = ""
    @State private var resent = false

    var body: some View {
        Section {
            Text("Te mandé un código de 6 cifras a **\(email)**. Vence en 10 minutos.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                CodeField(label: String(localized: "Código"), text: $code, prompt: "123456", onSubmit: verify)
                    .textContentType(.oneTimeCode)
                Button("Entrar", action: verify)
                    .buttonStyle(.hiveProminent)
                    .disabled(code.filter(\.isNumber).count != 6)
            }
            HStack(spacing: 16) {
                Button(resent ? "Te mandé otro" : "Mandarme otro código") {
                    Task {
                        await account.sendCode(to: email)
                        resent = account.error == nil
                    }
                }
                .disabled(resent)
                Button("Usar otro mail") { account.cancelCode() }
            }
            .buttonStyle(.link)
        } header: {
            Text("Revisá tu mail")
        } footer: {
            SettingsFooter(String(localized: "Si no llega, fijate en la carpeta de spam."))
        }
    }

    private func verify() {
        Task { await account.verify(code: code) }
    }
}

// MARK: - Aprobar esta computadora

private struct AccountApprovalSections: View {
    let account: AccountModel
    let code: String
    let expired: Bool
    @State private var showKit = false
    @State private var kitCode = ""
    @State private var deleting = false

    var body: some View {
        Section {
            Text("En una computadora donde ya usás la cuenta, abrí **Ajustes › Cuenta** y escribí este código:")
                .fixedSize(horizontal: false, vertical: true)
            Text(code)
                .font(HiveFont.code)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .opacity(expired ? 0.35 : 1)
                .accessibilityLabel("Código de verificación \(code.map(String.init).joined(separator: " "))")
            if expired {
                HStack {
                    Text("El código venció.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Pedir otro código") { Task { await account.renewPairing() } }
                        .buttonStyle(.hiveProminent)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Esperando la aprobación…").foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Aprobá esta computadora")
        } footer: {
            SettingsFooter(String(localized: "Con el código se comprueba que la computadora nueva es la que tenés adelante. Vence en 10 minutos."))
        }
        Section {
            if showKit {
                CodeField(label: String(localized: "Kit"), text: $kitCode, prompt: "XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX", onSubmit: recover)
                HStack {
                    Button("Cancelar") {
                        showKit = false
                        kitCode = ""
                    }
                    Spacer()
                    Button("Entrar con el kit", action: recover)
                        .buttonStyle(.hiveProminent)
                        .disabled(kitCode.filter { $0.isLetter || $0.isNumber }.count != 28)
                }
            } else {
                Button("Usar el kit de recuperación") { showKit = true }
            }
        } footer: {
            SettingsFooter(String(localized: "Si no tenés ninguna otra a mano: el kit es el código largo que guardaste al crear la cuenta."))
        }
        Section {
            Button("Salir de la cuenta") { Task { await account.signOut() } }
            Button("Borrar la cuenta…", role: .destructive) { deleting = true }
                .foregroundStyle(Theme.danger)
        } footer: {
            SettingsFooter(String(localized: "Si perdiste todas tus computadoras y el kit, podés borrar la cuenta y empezar de nuevo: tus datos no se pueden recuperar."))
        }
        .sheet(isPresented: $deleting) { DeleteAccountSheet(account: account, approved: false) }
    }

    private func recover() {
        Task { await account.recover(with: kitCode) }
    }
}

// MARK: - La cuenta lista

private struct AccountReadySections: View {
    let account: AccountModel
    let now: Date
    @State private var deleting = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var removing: AccountModel.Device?
    @State private var replacingKit = false

    var body: some View {
        if let due = account.info?.deletionDueAt {
            Section {
                Callout(icon: "exclamationmark.triangle.fill", color: Theme.danger,
                        title: String(localized: "Tu cuenta se va a borrar el \(AccountModel.dateText(due))"),
                        text: String(localized: "Se pidió con el código que llegó a tu mail. Si no fuiste vos, cancelalo y sacá la computadora que no conozcas."),
                        action: (String(localized: "Cancelar el borrado"), { Task { await account.cancelDeletion() } }))
            }
        }
        if !account.kitSaved || account.kitRevoked {
            Section {
                Callout(icon: "key.fill", color: Theme.accent,
                        title: account.kitRevoked ? String(localized: "Tu kit de recuperación ya no sirve: hace falta uno nuevo") : String(localized: "Todavía no guardaste tu kit de recuperación"),
                        text: String(localized: "Sin el kit, si perdés tus computadoras perdés tus datos."),
                        action: (String(localized: "Crear el kit"), { Task { await account.newKit(); await account.refresh() } }))
            }
        }
        ForEach(account.invites) { invite in
            PairingInviteSection(account: account, invite: invite, now: now)
        }
        AccountSyncSections(account: account, now: now)
        Section("Cuenta") {
            LabeledContent("Mail", value: account.email ?? "")
            if let info = account.info {
                LabeledContent("Espacio") {
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("\(Self.bytes(info.usageBytes)) de \(Self.bytes(info.quotaBytes))")
                        ProgressView(value: Double(info.usageBytes), total: Double(max(info.quotaBytes, 1)))
                            .frame(width: 140)
                    }
                }
            }
        }
        Section {
            ForEach(account.devices) { device in
                DeviceRow(device: device, now: now) {
                    if device.current {
                        newName = device.name
                        renaming = true
                    } else {
                        removing = device
                    }
                }
            }
        } header: {
            Text("Dispositivos")
        } footer: {
            SettingsFooter(String(localized: "Para sumar otra, entrá con tu mail en ella: te va a mostrar un código para escribir acá."))
        }
        Section {
            Button("Crear un kit nuevo…") { replacingKit = true }
        } header: {
            Text("Kit de recuperación")
        } footer: {
            SettingsFooter(String(localized: "Si perdiste el kit o alguien más lo vio. El anterior deja de servir."))
        }
        Section {
            Button("Salir de la cuenta en esta computadora") { Task { await account.signOut() } }
            Button("Borrar la cuenta…", role: .destructive) { deleting = true }
                .foregroundStyle(Theme.danger)
        } footer: {
            SettingsFooter(String(localized: "Salir no borra nada de tu cuenta. De esta computadora se quitan las sesiones de tus otras computadoras; si volvés a entrar con tu mail y la aprobás, reaparecen."))
        }
        .sheet(isPresented: $deleting) { DeleteAccountSheet(account: account, approved: true) }
        .alert("Nombre de esta computadora", isPresented: $renaming) {
            TextField("Nombre", text: $newName)
            Button("Cancelar", role: .cancel) {}
            Button("Guardar") { Task { await account.rename(to: newName) } }
        } message: {
            Text("Se guarda cifrado: solo lo ven tus computadoras.")
        }
        .confirmationDialog("¿Sacar «\(removing?.name ?? "")» de la cuenta?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Sacar", role: .destructive) {
                if let removing { Task { await account.remove(removing) } }
            }
        } message: {
            Text("Deja de sincronizar al instante. Lo que ya tiene en su disco queda ahí. Tu kit de recuperación también se cambia: vas a tener que guardar uno nuevo.")
        }
        .confirmationDialog("¿Crear un kit nuevo?", isPresented: $replacingKit) {
            Button("Crear el kit nuevo") { Task { await account.newKit() } }
        } message: {
            Text("El kit que tenés deja de servir. Vas a tener que guardar el nuevo.")
        }
    }

    static func bytes(_ count: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: count)
    }
}

/// Una computadora de la lista.
/// «Qué se guarda» en esta computadora y cómo va.
private struct AccountSyncSections: View {
    let account: AccountModel
    let now: Date
    @AppStorage(AppSettings.saveProjectsKey) private var projects = true
    @AppStorage(AppSettings.saveHistoryKey) private var history = true
    @AppStorage(AppSettings.saveConversationsKey) private var conversations = true

    var body: some View {
        Section {
            status
            if account.rejectedItems > 0 {
                Label {
                    Text("Algo de tu cuenta llegó cambiado o viejo y no se usó (\(account.rejectedItems)). Lo de esta computadora sigue como estaba. Si no se va solo, revisá que todas tengan la última versión de Havebee.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.shield.fill")
                        .foregroundStyle(Theme.danger)
                }
            }
        } header: {
            Text("Cómo va")
        }
        Section {
            Toggle("Proyectos y ajustes", isOn: $projects)
            Toggle("Historial de las sesiones", isOn: $history)
            Toggle("Conversaciones de los agentes", isOn: $conversations)
        } header: {
            Text("Qué se guarda desde esta computadora")
        } footer: {
            SettingsFooter(String(localized: """
                Todo va cifrado: solo lo pueden leer tus computadoras. Si desmarcás el historial o las conversaciones, \
                se borra de tu cuenta lo que esta computadora había guardado; acá queda todo. Sin conversaciones, \
                para seguir una sesión en otra computadora esta tiene que estar prendida.
                """))
        }
    }

    @ViewBuilder private var status: some View {
        switch account.syncStatus {
        case .starting:
            Label("Preparando…", systemImage: "arrow.triangle.2.circlepath")
                .foregroundStyle(Theme.secondaryText)
        case .upToDate(let date):
            Label("Todo al día · \(Self.ago(date, now: now))", systemImage: "checkmark.circle")
        case .saving(let done, let total):
            VStack(alignment: .leading, spacing: 6) {
                Label("Guardando… \(done) de \(total) archivos", systemImage: "arrow.up.circle")
                ProgressView(value: Double(done), total: Double(max(total, 1)))
            }
        case .problem(let message):
            Label {
                Text(message)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.danger)
            }
        }
    }

    static func ago(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return String(localized: "recién") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = AppLanguage.locale
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

private struct DeviceRow: View {
    let device: AccountModel.Device
    let now: Date
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "laptopcomputer")
                .font(HiveIcon.button)
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                Text(detail)
                    .font(HiveFont.secondary)
                    .foregroundStyle(device.approved ? Theme.secondaryText : Theme.info)
            }
            Spacer()
            Button(device.current ? "Cambiar nombre…" : "Sacar", action: action)
                .controlSize(.small)
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        if device.current { return String(localized: "Esta computadora") }
        if !device.approved { return String(localized: "Esperando aprobación") }
        guard let seen = device.lastSeen else { return String(localized: "Todavía no se conectó") }
        return String(localized: "Se conectó \(RelativeTime.string(seen, relativeTo: now))")
    }
}

/// «Una computadora nueva quiere entrar»: se aprueba escribiendo el código que muestra.
private struct PairingInviteSection: View {
    let account: AccountModel
    let invite: PairingInvite
    let now: Date
    @State private var code = ""

    var body: some View {
        Section {
            Text("Aprobá solo si estás frente a esa computadora. Escribí el código que muestra en su pantalla; si alguien te lo pasa por mensaje o por teléfono, no lo escribas. Si no la conocés, rechazala.")
                .fixedSize(horizontal: false, vertical: true)
            CodeField(label: String(localized: "Código"), text: $code, prompt: "XXXX-XXXX-XXXX-XXXX", onSubmit: approve)
            HStack {
                Button("Rechazar") { Task { await account.reject(invite) } }
                Spacer()
                Button("Sumar la computadora", action: approve)
                    .buttonStyle(.hiveProminent)
                    .disabled(code.filter { $0.isLetter || $0.isNumber }.count != 16)
            }
        } header: {
            Label("Una computadora nueva quiere entrar · \(RelativeTime.string(invite.createdAt, relativeTo: now))",
                  systemImage: "person.badge.key")
                .foregroundStyle(Theme.accent)
        }
    }

    private func approve() {
        Task { await account.approve(invite, code: code) }
    }
}

/// Un campo para códigos: la etiqueta normal y lo que se escribe en monoespaciada.
private struct CodeField: View {
    let label: String
    @Binding var text: String
    let prompt: String
    let onSubmit: () -> Void

    var body: some View {
        LabeledContent(label) {
            TextField(label, text: $text, prompt: Text(verbatim: prompt))
                .labelsHidden()
                .font(HiveFont.mono)
                .multilineTextAlignment(.trailing)
                .onSubmit(onSubmit)
        }
    }
}

// MARK: - Kit de recuperación

struct RecoveryKitSheet: View {
    let account: AccountModel
    let kit: AccountModel.KitPrompt
    @State private var group = ""
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Tu kit de recuperación").font(HiveFont.title)
                Text("Si perdés todas tus computadoras, con este código recuperás la cuenta. Solo lo tenés vos: si lo perdés, nadie puede recuperar tus datos.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(Self.lines(kit.code))
                .font(HiveFont.code)
                .lineSpacing(6)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: HiveCard.rowRadius, style: .continuous))
            HStack {
                Button(copied ? "Copiado" : "Copiar") {
                    RecoveryKitOutput.copy(kit.code)
                    copied = true
                }
                Button("Imprimir…") { RecoveryKitOutput.print(kit.code, email: account.email) }
                Spacer()
                Text("Guardalo en tu gestor de contraseñas o imprimilo.")
                    .font(HiveFont.secondary)
                    .foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Para seguir, escribí el **grupo \(kit.group)** del kit que guardaste:")
                HStack {
                    TextField("Grupo \(kit.group)", text: $group, prompt: Text(verbatim: "XXXX"))
                        .labelsHidden()
                        .font(HiveFont.mono)
                        .frame(width: 110)
                        .onSubmit(confirm)
                    if let error = account.error {
                        Text(error)
                            .font(HiveFont.secondary)
                            .foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Lo guardé", action: confirm)
                        .buttonStyle(.hiveProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(group.filter { $0.isLetter || $0.isNumber }.count != 4)
                }
            }
        }
        .padding(24)
        .frame(width: 520)
        .interactiveDismissDisabled()
    }

    private func confirm() {
        account.confirmKit(group)
    }

    /// Los 7 grupos en dos renglones: 4 y 3.
    static func lines(_ code: String) -> String {
        let groups = code.split(separator: "-")
        return groups.prefix(4).joined(separator: "-") + "\n" + groups.dropFirst(4).joined(separator: "-")
    }
}

/// Copiar e imprimir el kit.
enum RecoveryKitOutput {
    /// Marcado como dato oculto: los gestores de portapapeles que respetan la marca no lo guardan.
    @MainActor
    static func copy(_ code: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(code, forType: .string)
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    }

    @MainActor
    static func print(_ code: String, email: String?) {
        let text = NSMutableAttributedString()
        let title = NSFont.systemFont(ofSize: HiveFont.Size.title, weight: .bold)
        let body = NSFont.systemFont(ofSize: HiveFont.Size.secondary)
        text.append(NSAttributedString(string: String(localized: "Kit de recuperación de Havebee") + "\n\n", attributes: [.font: title]))
        if let email {
            text.append(NSAttributedString(string: String(localized: "Cuenta: \(email)") + "\n\n", attributes: [.font: body]))
        }
        text.append(NSAttributedString(string: RecoveryKitSheet.lines(code) + "\n\n",
                                       attributes: [.font: NSFont.monospacedSystemFont(ofSize: HiveFont.Size.title, weight: .semibold)]))
        text.append(NSAttributedString(string: String(localized: "Con este código recuperás tu cuenta si perdés todas tus computadoras. Guardalo en un lugar seguro y no se lo muestres a nadie: con él y tu mail se pueden leer tus datos."),
                                       attributes: [.font: body]))
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 468, height: 640))
        view.textStorage?.setAttributedString(text)
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.isVerticallyCentered = false
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = String(localized: "Kit de recuperación de Havebee")
        operation.run()
    }
}

// MARK: - Borrar la cuenta

struct DeleteAccountSheet: View {
    let account: AccountModel
    /// Desde una aprobada se cancela ahí mismo; desde una sin aprobar, desde otra.
    let approved: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var sent = false
    @State private var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("¿Borrar tu cuenta?").font(HiveFont.title)
            Text(approved ? "La cuenta se borra en 72 horas. Te aviso por mail y en todas tus computadoras, y hasta entonces lo podés cancelar desde cualquiera de ellas. Después se borra del servidor todo lo que guardaste (proyectos, historial y conversaciones) y se cierra la cuenta en todas tus computadoras. Lo que está en cada computadora no se toca."
                 : "La cuenta se borra en 72 horas. Te aviso por mail y en todas tus computadoras, y hasta entonces se puede cancelar desde una computadora aprobada. Después se borra del servidor todo lo que guardaste (proyectos, historial y conversaciones) y se cierra la cuenta en todas tus computadoras. Lo que está en cada computadora no se toca.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if sent {
                Text("Escribí el código que te mandé a **\(account.email ?? String(localized: "tu mail"))**:")
                TextField("Código", text: $code, prompt: Text(verbatim: "123456"))
                    .textContentType(.oneTimeCode)
                    .font(HiveFont.mono)
                    .labelsHidden()
                    .frame(width: 140)
            }
            if let error = account.error {
                Text(error)
                    .font(HiveFont.secondary)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancelar") {
                    account.error = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                if sent {
                    Button("Borrar la cuenta", role: .destructive) {
                        Task {
                            if await account.deleteAccount(code: code) { dismiss() }
                        }
                    }
                    .disabled(code.filter(\.isNumber).count != 6 || account.busy)
                } else {
                    Button("Mandarme el código") {
                        Task { sent = await account.requestDeleteCode() }
                    }
                    .disabled(account.busy)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}
