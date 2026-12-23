import HiveCore
import SwiftUI

enum HiveLayout: String {
    /// Barra lateral con el árbol Proyectos → Ramas → Sesiones.
    case tree
    /// Barra angosta con los proyectos y las sesiones como pestañas.
    case compact

    var other: HiveLayout { self == .tree ? .compact : .tree }
    var name: String { self == .tree ? String(localized: "Vista de árbol") : String(localized: "Vista compacta") }
    var symbol: String { self == .tree ? "list.bullet.indent" : "rectangle.split.3x1" }
}

struct ContentView: View {
    @Environment(AppStore.self) private var store
    @AppStorage("layout") private var layout: HiveLayout = .tree
    var stats: UsageStats = .shared

    var body: some View {
        Group {
            switch layout {
            case .tree:
                NavigationSplitView {
                    SidebarView()
                        .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 440)
                } detail: {
                    DetailView(selection: store.selection)
                }
            case .compact:
                CompactLayout()
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // En una sesión los comandos van en su barra de abajo: la esquinita taparía el prompt.
            if !showsSession { CommandsDock() }
        }
        .overlay(alignment: .bottom) {
            UndoToastView()
                .background(FloatingZone())
                .padding(.bottom, 18)
        }
        .overlay(alignment: .top) {
            IncomingHandoffBanner()
                .background(FloatingZone())
                .padding(.top, 10)
        }
        .overlay(alignment: .top) {
            // Debajo de las pestañas y del aviso de llegada: pueden quedar un rato y no los tapan.
            VStack(spacing: 8) {
                GitProblemBanner()
                    .background(FloatingZone())
                UsageStatsNotice(stats: stats)
                    .background(FloatingZone())
            }
            .padding(.top, 52)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    store.showSwitcher = true
                } label: {
                    Label("Buscar", systemImage: "magnifyingglass")
                }
                .labelStyle(.bar)
                .help("Ir a un proyecto, rama, sesión o comando (⌘K)")
            }
            // Con una sesión está en «Acciones»: se usa poco, y ese lugar es de la sesión.
            if !showsSession {
                ToolbarGap(placement: .navigation)
                ToolbarItem(placement: .navigation) {
                    Button {
                        layout = layout.other
                    } label: {
                        Label(layout.other.name, systemImage: layout.other.symbol)
                    }
                    .labelStyle(.bar)
                    .help(layout == .tree ? "Cambiar a la vista compacta (proyectos y pestañas)" : "Cambiar a la vista de árbol")
                }
                .hidesFirst()
            }
        }
        .tint(Theme.accent)
        .modifier(StoreDialogs())
    }

    private var showsSession: Bool {
        if case .session? = store.selection { return true }
        return false
    }
}

struct DetailView: View {
    @Environment(AppStore.self) private var store
    /// Lo elegido, leído por quien la muestra (ver `CompactLayout`).
    let selection: SidebarItem?

    var body: some View {
        switch selection {
        case .session(let id)? where store.sessionContext(id) != nil:
            SessionDetailView(sessionId: id)
        case .branch(let id)? where store.branchContext(id) != nil:
            BranchDetailView(branchId: id)
        case .project(let id)? where store.project(id)?.isScratch == true:
            if let branch = store.project(id)?.branches.first { BranchDetailView(branchId: branch.id) }
        case .project(let id)? where store.project(id) != nil:
            ProjectDetailView(projectId: id)
        default:
            EmptyDetailView()
        }
    }
}

/// Sin nada elegido: el Inicio si ya hay proyectos, la bienvenida si no.
struct EmptyDetailView: View {
    @Environment(AppStore.self) private var store
    var monitor: UsageMonitor = .shared

    var body: some View {
        if store.repoProjects.isEmpty {
            WelcomeView()
        } else {
            HomeView(monitor: monitor)
        }
    }
}

/// Alertas y diálogos que dispara el store desde cualquier lugar de la app.
private struct StoreDialogs: ViewModifier {
    @Environment(AppStore.self) private var store

    func body(content: Content) -> some View {
        @Bindable var store = store
        @Bindable var replies = store.homeReplies
        content
            .sheet(isPresented: $replies.showsMany) { ReplyToManySheet() }
            .sheet(isPresented: $store.showsNight, onDismiss: store.errandSheetClosed) { NightSheet() }
            .sheet(item: $store.raceTarget, onDismiss: store.errandSheetClosed) { RaceSheet(target: $0) }
            .sheet(item: $store.newBranchTarget) { target in
                NewBranchSheet(projectId: target.id, initialBranch: target.initialBranch)
            }
            .sheet(item: $store.newSessionTarget) { target in
                NewSessionSheet(target: target)
            }
            .sheet(item: $store.customizeTarget) { target in
                CustomizeProjectSheet(projectId: target.id)
            }
            .sheet(item: $store.commandEditor) { target in
                CommandEditorSheet(target: target)
            }
            .sheet(item: $store.mcpEditor) { target in
                MCPEditorSheet(target: target)
            }
            .sheet(item: $store.diffTarget) { target in
                DiffSheet(target: target)
            }
            .sheet(item: Binding(get: { store.pendingRemoval?.isWorktree == true ? store.pendingRemoval : nil },
                                 set: { store.pendingRemoval = $0 })) { removal in
                WorktreeRemovalSheet(removal: removal)
            }
            .sheet(item: $store.handoffSheet) { sheet in
                HandoffSheetView(sheet: sheet)
            }
            .sheet(isPresented: $store.showSwitcher, onDismiss: { store.switcherQuery = "" }) {
                QuickSwitcher(query: store.switcherQuery)
            }
            .alert(store.alert?.title ?? "", isPresented: alertPresence, presenting: store.alert) { alert in
                if let title = alert.actionTitle {
                    // Si la acción abre otra alerta, se encola y aparece cuando se cierra esta.
                    Button(title, role: alert.isDestructive ? .destructive : nil) { alert.action?() }
                    Button(alert.cancelTitle ?? String(localized: "Cancelar"), role: .cancel) {}
                } else {
                    Button(alert.cancelTitle ?? "OK", role: .cancel) {}
                }
            } message: { alert in
                Text(alert.message)
            }
            .confirmationDialog("¿Hacer checkout de «\(store.pendingCheckout?.branchName ?? "")»?",
                                isPresented: presence(\.pendingCheckout), titleVisibility: .visible,
                                presenting: store.pendingCheckout) { pending in
                Button("Hacer checkout") { store.confirmCheckout(pending) }
                Button("Cancelar", role: .cancel) { store.cancelCheckout(pending) }
            } message: { pending in
                Text(pending.message)
            }
            .confirmationDialog(store.pendingRemoval?.title ?? "", isPresented: Binding(
                get: { store.pendingRemoval != nil && store.pendingRemoval?.isWorktree != true },
                set: { if !$0 && store.pendingRemoval?.isWorktree != true { store.pendingRemoval = nil } }),
                                titleVisibility: .visible, presenting: store.pendingRemoval) { removal in
                switch removal.item {
                case .branch:
                    Button("Quitar de Havebee") { store.remove(removal.item) }
                case .session(let id):
                    if removal.offersArchive {
                        Button("Archivarla") { store.archive(id) }
                    }
                    Button("Eliminar sesión", role: .destructive) { store.remove(removal.item) }
                case .project:
                    Button("Quitar de Havebee", role: .destructive) { store.remove(removal.item) }
                }
                Button("Cancelar", role: .cancel) {}
            } message: { removal in
                Text(removal.message)
            }
            .alert("Renombrar", isPresented: presence(\.rename), presenting: store.rename) { request in
                TextField("Nombre", text: $store.renameText)
                Button("Guardar") { store.commitRename(request) }
                Button("Cancelar", role: .cancel) {}
            }
    }

    private func presence<T>(_ keyPath: ReferenceWritableKeyPath<AppStore, T?>) -> Binding<Bool> {
        Binding(get: { store[keyPath: keyPath] != nil },
                set: { if !$0 { store[keyPath: keyPath] = nil } })
    }

    /// Al cerrarse, saca de la cola justo la alerta que se mostró (y no la siguiente).
    private var alertPresence: Binding<Bool> {
        let shown = store.alert?.id
        return Binding(get: { store.alert != nil },
                       set: { if !$0, let shown { store.dismissAlert(shown) } })
    }
}
