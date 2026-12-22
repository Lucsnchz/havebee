import AppKit
import HiveCore
import SwiftUI

/// Vista compacta: barra angosta con los proyectos y las sesiones del proyecto como pestañas.
struct CompactLayout: View {
    @Environment(AppStore.self) private var store
    @State var rail = RailModel()

    var body: some View {
        // El riel, las pestañas y el detalle salen de esta misma lectura de la selección: nunca
        // muestran proyectos distintos.
        let selection = store.selection
        let current = store.currentProjectId
        HStack(spacing: 0) {
            ProjectRail(current: current, rail: rail)
            Divider()
            if let id = current, let project = store.project(id) {
                VStack(spacing: 0) {
                    ProjectTabBar(project: project)
                        .sharesSessionSurface(selection?.isSession == true)
                    DetailView(selection: selection)
                }
            } else {
                EmptyDetailView()
            }
        }
        .overlay { RailLabelView(rail: rail) }
        .coordinateSpace(name: RailModel.space)
    }
}

// MARK: - Barra de proyectos

private struct ProjectRail: View {
    @Environment(AppStore.self) private var store
    /// El proyecto abierto, leído por `CompactLayout` junto con lo que muestra a la derecha.
    let current: UUID?
    let rail: RailModel
    @State private var dropTargeted = false
    @GestureState private var isDragging = false
    /// Con «Reducir movimiento», los proyectos cambian de lugar sin deslizarse.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // El mismo orden que el árbol y que ⌃⌘1…⌃⌘9: fijados, activos de hoy, apagados y «Terminales».
        let items = store.visibleProjects
        VStack(spacing: 0) {
            HomeRailItem(selected: current == nil)
                .railRow(.home, in: rail)
                .padding(.top, 12)
            Divider()
                .padding(.horizontal, 16)
                .padding(.top, 10)
            ScrollView(.vertical, showsIndicators: false) {
                projectList(items)
                    .background(RailAnchor(rail: rail))
                    .padding(.vertical, 14)
                    .animation(slide, value: items.map(\.id))
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(RailModel.space)) } action: { rail.showList($0) }
            Divider().padding(.horizontal, 16)
            if let index = items.firstIndex(where: { $0.group == .scratch }) {
                RailItem(project: items[index].project, isCurrent: items[index].id == current, isActive: items[index].isActive,
                         shortcut: HiveCommands.Shortcut.project(index))
                    .railRow(.project(items[index].id), in: rail)
                    .padding(.top, 10)
            }
            UpdateReadyButton(compact: true, insets: EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0))
            // Los límites de las cuentas y el acceso al panel de IAs.
            UsageSummary(compact: true, insets: EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0))
            Button {
                store.addProjectInteractive()
            } label: {
                Image(systemName: "plus")
                    .font(HiveIcon.button.weight(.semibold))
                    .frame(width: 40, height: 40)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Agregar proyecto (⌘O); también podés soltar carpetas acá")
            .accessibilityLabel("Agregar proyecto")
            .padding(.vertical, 12)
        }
        .frame(width: RailModel.width)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(RailModel.space)) } action: { rail.bounds = $0 }
        .background(VisualEffectBackground(material: .sidebar))
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        // Soltar carpetas de repos agrega cada una como proyecto.
        .dropDestination(for: URL.self) { urls, _ in
            let folders = CompactLayout.droppedFolders(urls)
            guard !folders.isEmpty else { return false }
            Task {
                for path in folders { await store.addProject(at: path) }
            }
            return true
        } isTargeted: { dropTargeted = $0 }
        // Con el puntero encima, los proyectos no cambian de lugar solos: el clic cae donde apuntás.
        .onHover { store.holdProjectOrder($0 || rail.drag != nil) }
        .onDisappear { store.holdProjectOrder(false) }
        .onContinuousHover(coordinateSpace: .named(RailModel.space)) { phase in
            if case .active(let point) = phase { rail.hover(point) } else { rail.hover(nil) }
        }
        .onChange(of: store.navigationVersion) { rail.navigated() }
        .onChange(of: items.map(\.id)) {
            if let id = rail.drag?.id { rail.projectsChanged(store.railPlaces(for: id)) }
        }
        // El sistema puede cortar un gesto sin avisar que terminó: el proyecto no queda en el aire.
        .onChange(of: isDragging) { _, dragging in
            if !dragging { endDrag() }
        }
        // En estos casos el sistema no siempre avisa que el puntero salió.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in rail.hide() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in rail.hide() }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in rail.hide() }
    }

    private var slide: Animation? { reduceMotion ? nil : .snappy(duration: 0.18) }

    /// Los proyectos, con un divisor fino después de los fijados. Mientras arrastrás uno, los demás ya están donde
    /// quedarían, y si no hay ninguno fijado aparece dónde soltarlo para fijarlo.
    private func projectList(_ items: [ProjectOrdering.Item]) -> some View {
        let drag = rail.drag
        let shown = drag.map { store.projectsPreview($0.id, at: $0.slot) } ?? items
        let order = shown.filter { $0.group != .scratch }
        let pinned = order.filter { $0.group == .pinned }.count
        let placement = RailList.place(pinned: pinned, others: order.count - pinned, dragging: drag != nil)
        return RailListLayout(order: order.map(\.id), placement: placement, drag: drag) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if item.group != .scratch {
                    let dragged = drag?.id == item.id
                    RailItem(project: item.project, isCurrent: item.id == current, isActive: item.isActive,
                             shortcut: HiveCommands.Shortcut.project(index))
                        .scaleEffect(dragged && !reduceMotion ? 1.06 : 1)
                        .shadow(color: .black.opacity(dragged ? 0.35 : 0), radius: 6, y: 2)
                        .railRow(.project(item.id), in: rail, isListed: true)
                        .animation(dragged && drag?.isOutside == false ? nil : slide, value: drag?.slot)
                        // Antes que el botón: hasta los 10 puntos es un clic.
                        .highPriorityGesture(reorder(item.id))
                        .layoutValue(key: RailListLayout.Piece.self, value: .project(item.id))
                        .zIndex(dragged ? 1 : 0)
                }
            }
            if placement.divider != nil {
                RailDivider()
                    .animation(slide, value: drag?.slot)
                    .layoutValue(key: RailListLayout.Piece.self, value: .divider)
            }
            if placement.pinHere != nil {
                PinHere()
                    .transition(.opacity)
                    .layoutValue(key: RailListLayout.Piece.self, value: .pinHere)
            }
        }
    }

    /// Arrastrar un proyecto a otro lugar. Con el puntero fuera del riel vuelve a donde estaba, y soltarlo ahí no
    /// cambia nada.
    private func reorder(_ id: UUID) -> some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .named(RailModel.space))
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { move(id, $0) }
            .onEnded { value in
                // Un salto: apretaste y soltaste más allá sin que llegara un movimiento en el medio.
                if rail.drag == nil { move(id, value) }
                let drop = withAnimation(slide) {
                    let drop = rail.drop(at: value.location)
                    if case .place(let slot)? = drop { store.placeProject(id, at: slot) }
                    return drop
                }
                store.holdProjectOrder(rail.contains(value.location))
                if drop == .click { store.openProject(id) }
            }
    }

    private func move(_ id: UUID, _ value: DragGesture.Value) {
        // Aparece «Fijar acá» y los demás le hacen lugar.
        withAnimation(rail.drag == nil ? slide : nil) {
            rail.dragged(id, start: value.startLocation, pointer: value.location) { store.railPlaces(for: id) }
        }
    }

    private func endDrag() {
        withAnimation(slide) { rail.endGesture() }
    }
}

/// Dónde soltar un proyecto para fijarlo, cuando no hay ninguno fijado.
private struct PinHere: View {
    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: "pin.fill")
                .font(HiveFont.secondary)
            Text("Fijar acá")
                .font(HiveFont.meta)
        }
        .foregroundStyle(.secondary)
        .frame(width: 62, height: RailList.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
    }
}

/// Ubica los proyectos del riel con las cuentas de `RailList`; el que se arrastra va debajo del puntero.
private struct RailListLayout: Layout {
    enum PieceKind: Equatable {
        case project(UUID)
        case divider, pinHere
    }

    struct Piece: LayoutValueKey {
        static let defaultValue: PieceKind? = nil
    }

    let order: [UUID]
    let placement: RailList.Placement
    let drag: RailDrag?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: RailModel.width, height: placement.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let index = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        for view in subviews {
            let y: CGFloat? = switch view[Piece.self] {
            case .project(let id): drag?.id == id ? drag?.y : index[id].map { placement.rows[$0] }
            case .divider: placement.divider
            case .pinHere: placement.pinHere
            case nil: nil
            }
            view.place(at: CGPoint(x: bounds.midX, y: bounds.minY + (y ?? 0)), anchor: .top, proposal: .unspecified)
        }
    }
}

extension CompactLayout {
    /// Las carpetas entre lo que se soltó en el riel, como rutas. Se mira el disco y no la barra
    /// final de la URL: Finder a veces manda referencias (file:///.file/id=…) o rutas sin la barra.
    static func droppedFolders(_ urls: [URL]) -> [String] {
        urls.compactMap { url in
            guard url.isFileURL else { return nil }
            let path = ((url as NSURL).filePathURL ?? url).path
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            return path
        }
    }
}

/// «Inicio» arriba del riel: lo que te espera en todos los proyectos.
private struct HomeRailItem: View {
    @Environment(AppStore.self) private var store
    /// Sin proyecto abierto (lo decide `CompactLayout`).
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        let activity = store.activity(of: store.projects.flatMap(\.activeSessions))
        Button {
            store.select(nil)
        } label: {
            ZStack(alignment: .leading) {
                RailIndicator(selected: selected, hovering: hovering)
                Image(nsImage: NSApp?.applicationIconImage ?? NSImage(named: NSImage.applicationIconName) ?? NSImage())
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 22, height: 22)
                    .frame(width: 40, height: 40)
                    .background(Color.primary.opacity(0.05),
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        ActivityBadge(activity: activity, outlined: true)
                            .offset(x: 7, y: -7)
                    }
                    .frame(maxWidth: .infinity)
            }
            .frame(width: 72, height: 56)
            .background {
                NavigationSelectionBackground(selected: selected, hovering: hovering)
                    .padding(.horizontal, 6)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(ActivityBadge.homeAccessibilityText(activity))
        .accessibilityHint("Lo que te espera en todos los proyectos (\(HiveCommands.Shortcut.home.description))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Refuerzo lateral de la selección; el fondo completo también señala dónde estás.
private struct RailIndicator: View {
    let selected: Bool
    let hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(selected ? Theme.selection : Color.primary.opacity(0.5))
            .frame(width: 4, height: selected ? 36 : (hovering ? 12 : 0))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selected)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
            .accessibilityHidden(true)
    }
}

struct RailItem: View {
    @Environment(AppStore.self) private var store
    let project: Project
    /// Es el proyecto abierto (lo decide `CompactLayout`, igual que lo que se ve a la derecha).
    let isCurrent: Bool
    /// Tiene algo prendido o se usó hoy. Si no, se ve atenuado (sin aro: no hay nada que mostrar).
    var isActive = true
    /// ⌃⌘N para ir a este proyecto (los nueve primeros).
    var shortcut: HiveCommands.Shortcut?
    @State private var hovering = false

    var body: some View {
        let selected = isCurrent
        let activity = store.activity(of: project)
        Button {
            store.openProject(project.id)
        } label: {
            ZStack(alignment: .leading) {
                RailIndicator(selected: selected, hovering: hovering)
                ProjectTile(project: project, size: 40, activity: activity, showsBadge: true)
                    .dimmedProject(DimmedProject.dims(isActive: isActive, isCurrent: selected, hovering: hovering))
                    .scaleEffect(hovering && !selected ? 1.04 : 1)
                    .frame(maxWidth: .infinity)
            }
            .frame(width: 72, height: 56)
            .background {
                NavigationSelectionBackground(selected: selected, hovering: hovering)
                    .padding(.horizontal, 6)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(Self.accessibilityText(project: project, activity: activity, isActive: isActive))
        .accessibilityValue(ActivityBadge.projectAccessibilityValue(activity))
        .accessibilityHint(shortcut.map { String(localized: "Abre el proyecto (\($0.description))") } ?? String(localized: "Abre el proyecto"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if project.isScratch, let branch = project.branches.first {
                ScratchMenu(project: project, branch: branch)
            } else {
                ProjectMenu(project: project)
            }
        }
    }

    /// «ecommerce, fijado, 2 sesiones te esperan» o «bevo, sin actividad hoy», como en el árbol. Si
    /// alguna pide permiso o trabaja, lo dice después (`accessibilityValue`).
    static func accessibilityText(project: Project, activity: Activity, isActive: Bool = true) -> String {
        ActivityBadge.projectAccessibilityLabel(project.name, pinned: project.pinned, activity: activity, isActive: isActive)
    }
}

/// Divisor fino entre los proyectos fijados y el resto.
private struct RailDivider: View {
    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.18))
            .frame(width: 28, height: 1)
            .accessibilityHidden(true)
    }
}

// MARK: - Pestañas

struct ProjectTabBar: View {
    @Environment(AppStore.self) private var store
    let project: Project
    @State var strip = TabStripModel()
    @Environment(\.sessionSurface) private var surface
    @GestureState private var isDragging = false
    /// Con «Reducir movimiento», las pestañas cambian de lugar sin deslizarse.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// La parte de la tira que se ve: no se mueve al desplazarla.
    private nonisolated static let visibleSpace = "tira"
    /// La tira entera, con las pestañas que quedaron afuera.
    fileprivate nonisolated static let stripSpace = String(localized: "pestañas")

    var body: some View {
        let (tabs, showBranch) = ProjectTabs.make(project)
        let places = Self.places(tabs)
        let order = strip.drag?.order(places) ?? places
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                ProjectTile(project: project, size: 18)
                    .accessibilityHidden(true)
                Text(project.name)
                    .font(HiveFont.secondary.weight(.bold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: 170, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 12)
            .help(project.path.tildePath)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Proyecto actual: \(project.name)")
            Divider().frame(height: 18)
            OverviewTab(project: project)
            Divider().frame(height: 18)
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    tabStrip(tabs, order: order, showBranch: showBranch, full: geometry.size.width - NewSessionButton.width(whole: false))
                    // Solo si no entran: los títulos se quedan con todo el lugar.
                    if strip.overflows {
                        AllTabsMenu(project: project, strip: strip)
                    }
                    NewSessionButton(project: project, whole: strip.hasSpare)
                }
            }
        }
        .frame(height: 40)
        // Sobre la terminal no hace falta la línea: es la misma superficie.
        .overlay(alignment: .bottom) { if surface == nil { Divider() } }
        .surfaceBackground()
        // La barra de herramientas también: con la del sistema quedaba una franja más clara y una línea arriba.
        .toolbarBackground(surface.map(AnyShapeStyle.init) ?? AnyShapeStyle(.windowBackground), for: .windowToolbar)
        .toolbarBackground(surface == nil ? .automatic : .visible, for: .windowToolbar)
        .onChange(of: places, initial: true) { before, places in
            strip.tabsChanged(places)
            // Al mover con el teclado la pestaña abierta, la tira va con ella (y no si se movió otra).
            if case .session(let id)? = store.selection, before != places, places.contains(where: { $0.id == id }),
               before.filter({ $0.id != id }) == places.filter({ $0.id != id }) {
                strip.reveal(id, animated: !reduceMotion)
            }
        }
        .onChange(of: showBranch) { _, shown in if !shown { strip.labels = [:] } }
        // El sistema puede cortar un gesto sin avisar que terminó: la pestaña no queda en el aire.
        .onChange(of: isDragging) { _, dragging in
            if !dragging { withAnimation(slide) { strip.endGesture() } }
        }
        // Clic con la rueda: lo mismo que la ✕ y que ⌘W (pregunta si el agente está trabajando, y se deshace).
        .onAppear { strip.middleClick = { [store] in store.requestArchive($0) } }
        .onDisappear { strip.endGesture() }
    }

    /// Las pestañas, con el borde difuminado del lado donde hay más. `full`: todo el lugar que hay para ellas.
    private func tabStrip(_ tabs: [ProjectTabs.Tab], order: [TabStrip.Tab], showBranch: Bool, full: CGFloat) -> some View {
        GeometryReader { geometry in
            ScrollView(.horizontal, showsIndicators: false) {
                SessionTabsLayout(availableWidth: max(0, geometry.size.width - Self.margin * 2), order: order, drag: strip.drag) {
                    if showBranch {
                        ForEach(TabStrip.runs(order)) { run in
                            if let branch = project.branches.first(where: { $0.id == run.id.branch }) {
                                BranchLabel(project: project, branch: branch)
                                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                                        strip.labels[branch.id] = $0
                                    }
                                    .animation(slide, value: strip.drag?.target)
                                    .transition(.opacity)
                                    .layoutValue(key: SessionTabsLayout.LabelRun.self, value: run)
                            }
                        }
                    }
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                        let dragged = strip.drag?.id == tab.id
                        SessionTab(project: project, branch: tab.branch, session: tab.session, index: index, count: tabs.count,
                                   strip: strip)
                            .modifier(DraggedTabStyle(dragged: dragged))
                            .animation(dragged ? nil : slide, value: strip.drag?.target)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.stripSpace)) } action: {
                                strip.frames[tab.id] = $0
                            }
                            // Antes que el botón: pasados los 5 puntos decide el arrastre.
                            .highPriorityGesture(reorder(tab.id))
                            .layoutValue(key: SessionTabsLayout.TabId.self, value: tab.id)
                            .zIndex(dragged ? 1 : 0)
                    }
                }
                .coordinateSpace(name: Self.stripSpace)
                .background(TabStripAnchor(strip: strip))
                // Al soltar se mide de nuevo aunque no haya cambiado: recién ahí se decide si hace falta la lista.
                .onGeometryChange(for: StripMeasure.self) { [dragging = strip.drag != nil] in
                    StripMeasure(frame: $0.frame(in: .named(Self.visibleSpace)), dragging: dragging)
                } action: {
                    strip.measured(strip: $0.frame, viewport: geometry.size.width, full: full - Self.margin * 2)
                }
                .padding(.horizontal, Self.margin)
                .frame(minHeight: geometry.size.height)
            }
            .coordinateSpace(name: Self.visibleSpace)
            .onChange(of: geometry.size.width) { _, width in
                strip.measured(viewport: width, full: full - Self.margin * 2)
            }
        }
        .overlay(alignment: .leading) { fade(strip.hasMore.left, to: .trailing) }
        .overlay(alignment: .trailing) { fade(strip.hasMore.right, to: .leading) }
        // La pestaña elegida con el teclado (⌘1…⌘9, ⇧⌘]) siempre queda a la vista.
        .onChange(of: store.selection, initial: true) { before, selection in
            guard case .session(let id)? = selection, tabs.contains(where: { $0.id == id }) else { return }
            strip.reveal(id, animated: before != selection && !reduceMotion)
        }
    }

    private func fade(_ shown: Bool, to edge: UnitPoint) -> some View {
        let color = surface ?? Color(nsColor: .windowBackgroundColor)
        return LinearGradient(colors: [color, color.opacity(0)], startPoint: edge == .trailing ? .leading : .trailing, endPoint: edge)
            .frame(width: TabStrip.fade)
            .opacity(shown ? 1 : 0)
            .animation(slide, value: shown)
            .allowsHitTesting(false)
    }

    private var slide: Animation? { reduceMotion ? nil : .snappy(duration: 0.18) }

    /// Antes de la primera pestaña y después de la última.
    private static let margin: CGFloat = 6

    private static func places(_ tabs: [ProjectTabs.Tab]) -> [TabStrip.Tab] {
        tabs.map { TabStrip.Tab(id: $0.id, branch: $0.branch.id) }
    }

    /// Arrastrar una pestaña a otro lugar. Empieza a los 5 puntos: menos que eso es un clic (elegir,
    /// renombrar, cerrar), y más también si no llegó a cambiar de lugar. Soltarla fuera de la tira la deja
    /// donde muestra el hueco.
    private func reorder(_ id: UUID) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(Self.visibleSpace))
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { strip.dragged(id, start: $0.startLocation, pointer: $0.location) }
            .onEnded { value in
                // Un salto: apretaste y soltaste más allá sin que llegara un movimiento en el medio.
                if strip.drag == nil { strip.dragged(id, start: value.startLocation, pointer: value.location) }
                let places = store.project(project.id).map { Self.places(ProjectTabs.make($0).tabs) } ?? []
                let drop = withAnimation(slide) {
                    let drop = strip.drop(at: value.location, among: places)
                    if case .move(let index)? = drop { store.moveTab(id, to: index) }
                    return drop
                }
                switch drop {
                case .click?: withAnimation(.snappy) { store.openByClick(id) }
                case .close?: store.requestArchive(id)
                case .move?, nil: break
                }
            }
    }
}

/// Dónde está la tira, y si se está arrastrando una pestaña.
private struct StripMeasure: Equatable {
    let frame: CGRect
    let dragging: Bool
}

/// Todas las pestañas en una lista. Está solo cuando no entran, y avisa si una que no se ve te espera.
struct AllTabsMenu: View {
    @Environment(AppStore.self) private var store
    let project: Project
    let strip: TabStripModel

    var body: some View {
        let (tabs, showBranch) = ProjectTabs.make(project)
        let hidden = store.activity(of: tabs.filter { strip.hidden.contains($0.id) }.map(\.session))
        let waiting = ActivityBadge.accessibilityPhrase(hidden)
        Menu {
            if showBranch {
                ForEach(TabStrip.runs(tabs.map { TabStrip.Tab(id: $0.id, branch: $0.branch.id) })) { run in
                    let first = tabs.firstIndex { $0.id == run.first } ?? 0
                    let mine = tabs[first...].prefix { $0.branch.id == run.id.branch }
                    Section(mine.first?.branch.name ?? "") { items(Array(mine)) }
                }
            } else {
                items(tabs)
            }
        } label: {
            HStack(spacing: 5) {
                ActivityBadge(activity: hidden)
                Text("Todas")
                Image(systemName: "chevron.down")
                    .font(HiveIcon.mark)
            }
            .font(HiveFont.secondary)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: true, vertical: false)
        .help(waiting.map { String(localized: "De las que no se ven, \($0). Las \(tabs.count) sesiones de \(project.name)") }
              ?? String(localized: "Las \(tabs.count) sesiones de \(project.name)"))
        .accessibilityLabel(waiting.map { String(localized: "Todas las sesiones de \(project.name). De las que no se ven, \($0)") }
                            ?? String(localized: "Todas las sesiones de \(project.name)"))
    }

    private func items(_ tabs: [ProjectTabs.Tab]) -> some View {
        ForEach(tabs) { tab in
            Toggle(isOn: Binding(get: { store.selection == .session(tab.id) || store.openPair?.contains(tab.id) == true }, set: { _ in store.select(.session(tab.id)) })) {
                Label { Text(Self.title(tab.session, store.runtimes[tab.id])) } icon: { Image(nsImage: AgentLogo.menuImage(tab.session.kind)) }
            }
        }
    }

    /// «Arreglar el checkout · Necesita permiso».
    static func title(_ session: Session, _ runtime: SessionRuntime?) -> String {
        let shown = SessionTitle.shown(session, running: runtime?.runningCommand)
        let name = shown.count > 60 ? shown.prefix(59) + "…" : shown
        guard let runtime, runtime.status != .dormant else { return name }
        let status = StatusStyle.of(status: runtime.status, unseen: runtime.unseen, kind: session.kind, background: runtime.backgroundAgents > 0)
        return "\(name) · \(status.text)"
    }
}

/// La rama de las pestañas que siguen, una sola vez: los títulos se quedan con el lugar.
private struct BranchLabel: View {
    let project: Project
    let branch: Branch

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.triangle.branch")
                .font(HiveIcon.mark)
                .foregroundStyle((branch.color ?? project.tint).color)
            // Acortada por el medio: el principio y el final son lo que distingue a una rama.
            Text(branch.name.middleTruncated(max: 24))
                .foregroundStyle(.secondary)
        }
        .font(HiveFont.meta.weight(.medium))
        .lineLimit(1)
        .fixedSize()
        .padding(.leading, 8)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .help("Rama \(branch.name): las pestañas que siguen")
        // Cada pestaña ya dice su rama.
        .accessibilityHidden(true)
    }
}

/// La pestaña que se arrastra va por encima de las demás, con fondo propio para que no se transparenten.
private struct DraggedTabStyle: ViewModifier {
    let dragged: Bool
    @Environment(\.sessionSurface) private var surface

    func body(content: Content) -> some View {
        content.background {
            if dragged {
                let shape = RoundedRectangle(cornerRadius: TabPill.radius, style: .continuous)
                shape.fill(surface ?? Color(nsColor: .windowBackgroundColor))
                    .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
                    .overlay { shape.fill(Color.primary.opacity(0.1)) }
                    .overlay { shape.strokeBorder(Color.primary.opacity(0.18)) }
            }
        }
    }
}

/// Ubica las pestañas una al lado de la otra, con los anchos de `TabStrip`, y la etiqueta de cada tramo
/// delante de su primera pestaña. Mientras se arrastra una, las demás ya ocupan el lugar en el que quedarían y
/// ella va debajo del puntero.
private struct SessionTabsLayout: Layout {
    struct TabId: LayoutValueKey {
        static let defaultValue: UUID? = nil
    }

    struct LabelRun: LayoutValueKey {
        static let defaultValue: TabStrip.Run? = nil
    }

    let availableWidth: CGFloat
    let order: [TabStrip.Tab]
    let drag: TabDrag?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: arrange(subviews).placement.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (widths, placement) = arrange(subviews)
        let index = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element.id, $0.offset) })
        for view in subviews {
            var x: CGFloat = 0
            var width: CGFloat?
            if let id = view[TabId.self], let i = index[id] {
                x = drag?.id == id ? drag?.x ?? 0 : placement.tabs[i]
                width = widths[i]
            } else if let run = view[LabelRun.self] {
                x = placement.labels[run.first] ?? 0
            }
            view.place(at: CGPoint(x: bounds.minX + x, y: bounds.midY), anchor: .leading,
                       proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }

    private func arrange(_ subviews: Subviews) -> (widths: [CGFloat], placement: TabStrip.Placement) {
        var natural: [UUID: CGFloat] = [:], labels: [UUID: CGFloat] = [:]
        for view in subviews {
            if let id = view[TabId.self] {
                natural[id] = view.sizeThatFits(.unspecified).width
            } else if let run = view[LabelRun.self] {
                labels[run.id.branch] = view.sizeThatFits(.unspecified).width
            }
        }
        var widths = TabStrip.widths(natural: order.map { natural[$0.id] ?? 0 },
                                     available: availableWidth - TabStrip.labelSpace(order, labels: labels))
        if let drag { widths = zip(order, widths).map { drag.widths[$0.id] ?? $1 } }
        return (widths, TabStrip.place(order, widths: widths, labels: labels))
    }
}

/// El fondo de una pestaña: la abierta es una pastilla del mismo gris que marca el proyecto abierto en el riel. La que
/// está al lado también está abierta, pero el teclado lo tiene la otra: solo el contorno.
private struct TabPill: View {
    static let radius: CGFloat = 8
    let selected: Bool
    let hovering: Bool
    var beside = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        shape
            .fill(selected ? Theme.selectionFill : Color.primary.opacity(hovering ? 0.06 : 0))
            .overlay { if beside { shape.strokeBorder(Theme.selection.opacity(0.45)) } }
    }
}

/// De qué lado está una sesión abierta con otra, en su pestaña o su fila.
struct PaneSideIcon: View {
    let side: SessionPair.Side

    var body: some View {
        Image(systemName: side.symbol)
            .font(HiveFont.meta)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

struct OverviewTab: View {
    @Environment(AppStore.self) private var store
    let project: Project
    @State private var hovering = false

    var body: some View {
        let selected: Bool = {
            switch store.selection {
            case .project(let id)?: id == project.id
            case .branch(let id)?: project.branches.contains { $0.id == id }
            default: false
            }
        }()
        Button {
            withAnimation(.snappy) { store.select(.project(project.id)) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2")
                Text("Resumen")
            }
            .font(HiveFont.secondary.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? .primary : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background { TabPill(selected: selected, hovering: hovering) }
            .padding(.horizontal, 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Resumen del proyecto: ramas, comandos y MCP")
        .accessibilityLabel("Resumen de \(project.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SessionTab: View {
    @Environment(AppStore.self) private var store
    let project: Project
    let branch: Branch
    let session: Session
    /// Su lugar en la tira.
    let index: Int
    let count: Int
    let strip: TabStripModel
    @State private var hovering = false
    /// Qué hacía el agente al llegar el mouse. Leerlo siempre redibujaría la pestaña a cada paso, y cambiarlo
    /// con el mouse encima puede volver a empezar la espera de la ayuda.
    @State private var doing: String?

    var body: some View {
        let selected = store.selection == .session(session.id)
        let side = store.openPair?.side(of: session.id)
        let rt = store.runtimes[session.id]
        let drift = store.agentDrift(session.id)
        let hasStatus = rt.map { $0.status != .dormant } ?? false
        Button {
            withAnimation(.snappy) { store.openByClick(session.id) }
        } label: {
            HStack(spacing: 6) {
                if let side { PaneSideIcon(side: side) }
                AgentLogo(kind: session.kind, size: 14)
                Text(SessionTitle.shown(session, running: rt?.runningCommand))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                // Si el agente se pasó a otra rama, se ve siempre: «→ mensajes». La misma prioridad que el
                // nombre: con uno largo (el automático, del primer pedido) los dos se acortan.
                if let drift {
                    DriftedBranch(drift: drift)
                        .font(HiveFont.meta)
                        .layoutPriority(1)
                }
            }
            .font(HiveFont.secondary.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected || side != nil ? .primary : .secondary)
            .padding(.leading, 12)
            // Sin estado, todo el lugar es del título, y la ✕ aparece encima.
            .padding(.trailing, hasStatus ? 30 : 12)
            .mask { TitleFade(active: hovering && !hasStatus) }
            // Todo el ancho que le toca: un título cortado mide unos puntos menos.
            .frame(minWidth: 96, maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .overlay(alignment: .trailing) {
                statusSlot(rt: rt)
                    .frame(width: 16)
                    .padding(.trailing, 8)
            }
            .background { TabPill(selected: selected, hovering: hovering, beside: side != nil && !selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background { OptionClick { store.viewBeside(session.id) } }
        .simultaneousGesture(TapGesture(count: 2).onEnded { store.beginRename(.session(session.id)) })
        .onHover {
            hovering = $0
            doing = $0 ? rt?.doing : nil
        }
        .onChange(of: rt?.status) { if hovering { doing = rt?.doing } }
        .help(helpText(rt: rt, drift: drift, side: side))
        .accessibilityLabel(accessibilityText(rt: rt, drift: drift, side: side))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: "Archivar") { store.requestArchive(session.id) }
        .accessibilityAction(named: "Renombrar") { store.beginRename(.session(session.id)) }
        // Lo que se hace arrastrando, sin el mouse.
        .accessibilityActions {
            if side == nil, store.canViewBeside(session.id) {
                Button("Ver al lado") { store.viewBeside(session.id) }
            }
            if index > 0 {
                Button("Mover a la izquierda") { store.moveTab(session.id, by: -1) }
                Button("Poner primera") { store.moveTab(session.id, to: 0) }
            }
            if index < count - 1 {
                Button("Mover a la derecha") { store.moveTab(session.id, by: 1) }
            }
        }
        .contextMenu { SessionMenu(project: project, branch: branch, session: session, isTab: true) }
    }

    /// El título y, si es lo que está corriendo, también el nombre de la sesión.
    private func names(_ rt: SessionRuntime?) -> [String] {
        let title = SessionTitle.shown(session, running: rt?.runningCommand)
        return title == session.name ? [title] : [title, session.name]
    }

    @ViewBuilder private func statusSlot(rt: SessionRuntime?) -> some View {
        ZStack {
            if let rt, !hovering {
                StatusIndicator(status: rt.status, unseen: rt.unseen, kind: session.kind, background: rt.backgroundAgents > 0)
            }
            if hovering {
                Button {
                    store.requestArchive(session.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(HiveIcon.mark)
                        .frame(width: 16, height: 16)
                        .background(Color.primary.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ProjectTabBar.stripSpace)) } action: {
                    strip.crosses[session.id] = $0
                }
                .onDisappear { strip.crosses[session.id] = nil }
                .help("Cerrar pestaña (\(HiveCommands.Shortcut.archive.description)): archiva la sesión; la podés restaurar desde la rama o con ⌘K")
            }
        }
    }

    /// El nombre entero, qué pasa y cómo llegar con el teclado, un renglón cada cosa.
    private func helpText(rt: SessionRuntime?, drift: AgentDrift?, side: SessionPair.Side?) -> String {
        let rename = side == nil && store.canViewBeside(session.id) ? String(localized: "Doble clic para renombrar · ⌥ clic para verla al lado") : String(localized: "Doble clic para renombrar")
        return [
            (project.isScratch ? names(rt) : names(rt) + [branch.name]).joined(separator: " · "),
            SessionHint.text(for: session, status: rt?.status ?? .dormant, notice: rt?.headline, doing: doing,
                             home: session.elsewhere.map(store.account.deviceName)),
            drift.map { DriftedBranch.description($0, from: branch) },
            side.map { "\($0.paneName) (\($0.shortcut))" },
            // ⌘N, en las nueve primeras.
            HiveCommands.Shortcut.tab(index).map { "\($0) · \(rename)" } ?? rename,
        ].compactMap { $0 }.joined(separator: "\n")
    }

    /// «Claude 1, rama main, Necesita permiso: Pide permiso para editar app.php».
    private func accessibilityText(rt: SessionRuntime?, drift: AgentDrift?, side: SessionPair.Side?) -> String {
        var parts = names(rt)
        if let side { parts.append(side.paneName.lowercased()) }
        if !project.isScratch { parts.append(String(localized: "rama \(branch.name)")) }
        if let drift { parts.append(String(localized: "el agente trabaja en \(drift.branchName)")) }
        if let rt, rt.status != .dormant { parts.append(rt.status.explained(by: rt.headline, kind: session.kind) ?? rt.status.label(for: session.kind)) }
        return parts.joined(separator: ", ")
    }
}

/// Difumina el final del título para que se lea la ✕ que aparece encima.
private struct TitleFade: View {
    let active: Bool

    var body: some View {
        HStack(spacing: 0) {
            Color.black
            if active {
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 20)
                Color.clear.frame(width: 26)
            }
        }
    }
}

/// "+" de la barra de pestañas: nueva sesión en la rama actual u otra. Lleva el nombre entero si no le saca lugar a ningún
/// título, y si no, «Nueva»: con el signo solo no se sabía qué hacía.
struct NewSessionButton: View {
    @Environment(AppStore.self) private var store
    let project: Project
    let whole: Bool

    nonisolated static func name(whole: Bool) -> String { whole ? String(localized: "Nueva sesión") : String(localized: "Nueva") }
    /// Fijo, para saber si el nombre entero entra sin tener que mostrarlo.
    nonisolated static func width(whole: Bool) -> CGFloat { whole ? 118 : 74 }

    var body: some View {
        let current = store.defaultBranch(for: project)
        Menu {
            if let current {
                Section(project.isScratch ? "En tu carpeta personal" : "En la rama \(current.name)") {
                    NewSessionItems(branchId: current.id)
                }
            }
            let others = project.branches.filter { $0.id != current?.id }
            if !others.isEmpty && !project.isScratch {
                Menu("En otra rama") {
                    ForEach(others) { branch in
                        Menu(branch.name) { NewSessionItems(branchId: branch.id) }
                    }
                }
            }
            if !project.isScratch {
                Divider()
                Button("Nueva rama…") { store.newBranchTarget = NewBranchTarget(id: project.id) }
            }
        } label: {
            Label(Self.name(whole: whole), systemImage: "plus").labelStyle(.bar)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: Self.width(whole: whole))
        .help("Nueva sesión (\(HiveCommands.Shortcut.newSession.description) crea una del mismo agente en esta rama)")
        .accessibilityLabel(Self.name(whole: true))
    }
}

/// Fondo translúcido nativo (el mismo material que la barra lateral de macOS).
struct VisualEffectBackground: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
    }
}
