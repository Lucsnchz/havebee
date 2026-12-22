import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// Un Inicio con muchos proyectos y sesiones en todos los estados, sin git ni procesos.
@MainActor
final class HomeWorld {
    let world = TestWorld()
    let store: AppStore
    private let folder = TempDir("hive-inicio")
    private(set) var ids: [String: UUID] = [:]

    struct Entry {
        let project: String
        let session: String
        var kind = SessionKind.claude
        var reply: String?
        var pending = false
        var branch = "main"
        var configure: (inout Session) -> Void = { _ in }
    }

    /// `heads`: la rama que tiene la carpeta principal de cada proyecto, si no es «main».
    /// `confirmed`: git ya confirmó esas ramas.
    init(_ entries: [Entry], heads: [String: String] = [:], confirmed: Bool = true, launchesInBackground: Bool = false) throws {
        world.now = Snapshot.now
        world.launchesInBackground = launchesInBackground
        let tints = TintColor.allCases
        var projects: [Project] = []
        for (index, entry) in entries.enumerated() {
            let used = Snapshot.now.addingTimeInterval(-Double(index + 1) * 780)
            var session = Session(name: entry.session, kind: entry.kind, createdAt: used, agentSessionId: "c-\(index)", lastMessage: entry.reply,
                                  lastActivityAt: used, autoNamed: false,
                                  pendingWork: entry.pending ? PendingAgentWork(launchId: UUID(), since: used) : nil)
            entry.configure(&session)
            ids[entry.session] = session.id
            if let id = session.agentSessionId { world.dir.write("claude/projects/example/\(id).jsonl", "{}\n") }
            if !projects.contains(where: { $0.name == entry.project }) {
                projects.append(Project(name: entry.project, path: folder.subdir(entry.project).path, color: tints[projects.count % tints.count], icon: .initials))
            }
            let p = projects.firstIndex { $0.name == entry.project }!
            if let b = projects[p].branches.firstIndex(where: { $0.name == entry.branch }) {
                projects[p].branches[b].sessions.append(session)
            } else {
                projects[p].branches.append(Branch(name: entry.branch, mode: .main, sessions: [session]))
            }
        }
        let mainHeads = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, heads[$0.name] ?? "main") })
        try StateStore(file: world.paths.stateFile).save(HiveState(projects: projects, mainHeads: mainHeads))
        store = world.makeStore()
        if confirmed { store.confirmedHeads = Set(projects.map(\.id)) }
    }

    func id(_ name: String) -> UUID { ids[name]! }
    func runtime(_ name: String) -> SessionRuntime { store.runtimes[id(name)]! }

    func set(_ name: String, _ status: SessionStatus, unseen: Bool = false, notice: String? = nil, doing: String? = nil) {
        let rt = runtime(name)
        // Con su proceso, como cualquier sesión en uno de esos estados.
        if !status.isExited && status != .dormant && rt.terminal == nil { rt.terminal = HiveTerminalView(frame: .zero) }
        rt.hooksSeen = true
        if rt.kind == .codex { rt.turnSignal = status == .working ? .working : status == .attention ? .blocked : .done }
        rt.status = status
        rt.unseen = unseen
        rt.statusNotice = notice
        rt.activityText = doing
        rt.workingSince = Snapshot.now.addingTimeInterval(-134)
    }

    var groups: [HomeSessionGroups.Group] {
        HomeSessionGroups.build(projects: store.projects, status: { [store] in store.runtimes[$0]?.status },
                                unseen: { [store] in store.runtimes[$0]?.unseen == true })
    }

    /// Lo que se ve un día cualquiera.
    static func busy() throws -> HomeWorld {
        let w = try HomeWorld([
            Entry(project: "app-movil", session: "Notificaciones push"),
            Entry(project: "panel", session: "Reporte de ventas", reply: "Agregué el filtro."),
            Entry(project: "tienda", session: "Agregá validación de stock", reply: "Listo: agregué la validación y los tests pasan."),
            Entry(project: "tienda", session: "Revisá los tests de pagos", kind: .codex, reply: "Los 42 tests pasan. Encontré dos lentos: el de reintentos y el de webhooks."),
            Entry(project: "landing", session: "Cambiá el hero", reply: "Cambié el título y la imagen del hero.", branch: "rediseño-de-la-portada-2027"),
            Entry(project: "api", session: "Migrá la API de pagos a la v2", reply: "La v1 queda como estaba."),
            Entry(project: "facturas", session: "Exportar PDF", kind: .codex, reply: "El PDF ya sale con el logo."),
            Entry(project: "correo", session: "Plantillas", kind: .grok, reply: "Armé tres plantillas."),
            Entry(project: "docs", session: "Claude 1", configure: { $0.lastActivityAt = nil }),
            Entry(project: "sitio", session: "Terminal 1", kind: .shell),
            Entry(project: "mapas", session: "Geocodificar direcciones viejas de clientes", reply: "Quedaron 12 sin resolver."),
        ])
        w.set("Notificaciones push", .attention, unseen: true, notice: "Pide permiso para Bash: php artisan migrate --force && php artisan db:seed --class=PermisosSeeder")
        w.set("Reporte de ventas", .failed, unseen: true, notice: "Anthropic está saturado: reintentá en un rato")
        w.set("Agregá validación de stock", .waiting, unseen: true)
        w.set("Revisá los tests de pagos", .waiting, unseen: true)
        w.set("Cambiá el hero", .waiting)
        w.set("Migrá la API de pagos a la v2", .working, doing: "Editando Order.php")
        w.set("Exportar PDF", .working)
        w.set("Plantillas", .paused, notice: "Llegaste al límite de uso. Se libera a las 15:00 y sigue sola")
        return w
    }
}

@MainActor
@Suite("Inicio", .serialized)
struct HomeViewTests {
    private func snapshot(_ w: HomeWorld, width: CGFloat, height: CGFloat = 1000, name: String) async {
        let reps = await Snapshot.render(EmptyDetailView().environment(w.store), size: CGSize(width: width, height: height), name: name,
                                         defaults: SnapshotDefaults().defaults)
        #expect(reps.count == 2)
        for rep in reps { #expect(Snapshot.distinctColors(rep) > 3) }
    }

    @Test("El Inicio en todos los estados: monitor de 1920, ventana mediana y angosta")
    func snapshots() async throws {
        let w = try HomeWorld.busy()
        #expect(w.groups.map(\.title) == ["Necesitan permiso", "Se cortaron", "Tu turno", "Trabajando", "En pausa", "Recientes"])
        // 1920 menos el riel de la vista compacta.
        await snapshot(w, width: 1848, name: "inicio-1920")
        await snapshot(w, width: 1200, name: "inicio-1200")
        await snapshot(w, width: 640, height: 1400, name: "inicio-angosto")
        // Con proyectos y todo archivado, dice cómo empezar.
        let quiet = try HomeWorld([HomeWorld.Entry(project: "tienda", session: "Claude 1", configure: { $0.archivedAt = Snapshot.now })])
        #expect(quiet.groups.isEmpty)
        await snapshot(quiet, width: 1848, height: 420, name: "inicio-sin-sesiones-1920")
    }

    @Test("Recién reabierta: las que quedaron a medias van primero, con «Retomar las 3», y dicen cuál no se puede")
    func interruptedSnapshots() async throws {
        let w = try HomeWorld([
            HomeWorld.Entry(project: "tienda", session: "Agregá validación de stock", pending: true),
            HomeWorld.Entry(project: "api", session: "Migrá la API de pagos a la v2", kind: .codex, pending: true),
            HomeWorld.Entry(project: "facturas", session: "Exportar PDF", kind: .grok, pending: true),
            HomeWorld.Entry(project: "landing", session: "Cambiá el hero", pending: true, branch: "rediseño"),
            HomeWorld.Entry(project: "docs", session: "Escribí la guía", reply: "Lista la guía."),
            HomeWorld.Entry(project: "sitio", session: "Terminal 1", kind: .shell),
        ])
        #expect(w.groups.map(\.title) == ["Quedaron a medias", "Recientes"])
        #expect(w.groups[0].items.count == 4)
        await snapshot(w, width: 1848, height: 620, name: "inicio-a-medias-1920")
        await snapshot(w, width: 900, height: 900, name: "inicio-a-medias-900")
    }

    @Test("Pesan distinto: fondo y borde de color solo si está frenada; un punto si te espera y no la viste")
    func weights() {
        func style(_ status: SessionStatus, unseen: Bool = false) -> StatusStyle { StatusStyle.of(status: status, unseen: unseen, kind: .claude) }
        for status in [SessionStatus.attention, .failed, .crashed(1)] {
            #expect(SessionCard.alertColor(style(status)) == style(status).color && HomeSessionCard.marks(style(status).glyph), "\(status)")
        }
        #expect(SessionCard.alertColor(style(.waiting, unseen: true)) == nil && HomeSessionCard.marks(style(.waiting, unseen: true).glyph))
        for status in [SessionStatus.waiting, .working, .paused, .idle, .dormant, .exited(0)] {
            #expect(SessionCard.alertColor(style(status)) == nil && !HomeSessionCard.marks(style(status).glyph), "\(status)")
        }
    }
}
