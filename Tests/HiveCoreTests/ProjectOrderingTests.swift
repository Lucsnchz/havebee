import Foundation
import Testing
@testable import HiveCore

/// Calendario con zona horaria fija: los bordes del día no dependen de la Mac que corre los tests.
private func rielCalendar(_ zone: String = "America/Argentina/Buenos_Aires") -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    return calendar
}

/// Una fecha con hora local en la zona del calendario.
private func rielDate(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

/// Un proyecto con una sola sesión usada en `used` (o sin sesiones).
private func rielProject(_ name: String, used: Date? = nil, pinned: Bool = false, archived: Bool = false) -> Project {
    let sessions = used.map { [Session(name: "Claude 1", kind: .claude, createdAt: $0, archivedAt: archived ? $0 : nil)] } ?? []
    return Project(name: name, path: "/\(name)", branches: [Branch(name: "main", mode: .main, sessions: sessions)], pinned: pinned)
}

@Suite("Orden de los proyectos (riel, árbol y ⌃⌘N)")
struct ProjectOrderingTests {
    let calendar = rielCalendar()
    /// Jueves 15 de octubre de 2026, 14:00 en Buenos Aires.
    var now: Date { rielDate(calendar, 2026, 10, 15, 14) }
    var today: Date { rielDate(calendar, 2026, 10, 15, 9) }
    var lastWeek: Date { rielDate(calendar, 2026, 10, 8, 18) }

    func ordering(live: Set<UUID> = [], busy: Set<UUID> = [], now: Date? = nil) -> ProjectOrdering {
        ProjectOrdering(now: now ?? self.now, calendar: calendar, liveSessions: live, busyProjects: busy)
    }

    @Test("Los fijados van primero y en el orden manual, estén activos o no")
    func pinnedFirst() {
        let a = rielProject("a", used: today)
        let p1 = rielProject("p1", used: lastWeek, pinned: true)
        let b = rielProject("b", used: lastWeek)
        let p2 = rielProject("p2", used: today, pinned: true)
        let items = ordering().arrange([a, p1, b, p2, .scratch(home: "/h")])
        #expect(items.map(\.project.name) == ["p1", "p2", "a", "b", "Terminales"])
        #expect(items.map(\.group) == [.pinned, .pinned, .active, .idle, .scratch])
    }

    @Test("Los activos siguen el orden manual, no el último uso: no saltan al usarlos")
    func activeKeepManualOrder() {
        let early = rielProject("temprano", used: rielDate(calendar, 2026, 10, 15, 8))
        let idle = rielProject("apagado", used: lastWeek)
        let late = rielProject("recién", used: rielDate(calendar, 2026, 10, 15, 13, 59))
        let items = ordering().arrange([idle, early, late])
        #expect(items.map(\.project.name) == ["temprano", "recién", "apagado"])
        #expect(items.map(\.isActive) == [true, true, false])
    }

    @Test("Una sesión prendida (trabajando o esperándote) cuenta como activa aunque su último uso sea viejo")
    func oldRunningSessionIsActive() throws {
        let running = rielProject("corriendo", used: lastWeek)
        let quiet = rielProject("quieto", used: lastWeek)
        let id = try #require(running.activeSessions.first?.id)
        let items = ordering(live: [id]).arrange([quiet, running])
        #expect(items.map(\.project.name) == ["corriendo", "quieto"])
        #expect(items.first?.group == .active)
        #expect(items.last?.group == .idle)
    }

    @Test("Abrirla no es usarla: un lanzamiento de hoy no la cuenta, escribirle o crearla hoy sí")
    func launchingIsNotUsing() {
        let opened = Project(name: "abierto", path: "/abierto", branches: [Branch(name: "main", mode: .main, sessions: [
            Session(name: "Claude 1", kind: .claude, createdAt: lastWeek, lastLaunchedAt: today, lastActivityAt: lastWeek),
            Session(name: "Gemini 1", kind: .gemini, createdAt: lastWeek, lastLaunchedAt: today),
        ])])
        let written = Project(name: "escrito", path: "/escrito", branches: [Branch(name: "main", mode: .main, sessions: [
            Session(name: "Codex 1", kind: .codex, createdAt: lastWeek, lastLaunchedAt: lastWeek, lastActivityAt: today),
        ])])
        let created = rielProject("creado", used: today)
        let order = ordering()
        #expect(!order.isActive(opened))
        #expect(order.isActive(written))
        #expect(order.isActive(created))
        #expect(order.arrange([opened, written, created]).map(\.project.name) == ["escrito", "creado", "abierto"])
        // El orden de las sesiones por uso reciente (pestañas, ⌘K) sí sigue contando el lanzamiento.
        #expect(opened.activeSessions[1].recency == today)
        #expect(opened.activeSessions[1].lastUsedAt == lastWeek)
    }

    @Test("Un comando corriendo también prende el proyecto")
    func busyProjectIsActive() {
        let server = rielProject("servidor")
        let other = rielProject("otro")
        let items = ordering(busy: [server.id]).arrange([other, server])
        #expect(items.map(\.project.name) == ["servidor", "otro"])
        #expect(ordering().isActive(server) == false)
    }

    @Test("Las sesiones archivadas no cuentan, aunque sean de hoy")
    func archivedDoesNotCount() {
        let project = rielProject("archivado", used: today, archived: true)
        #expect(!ordering().isActive(project))
        #expect(ordering().group(of: project) == .idle)
    }

    @Test("Borde de medianoche: cuenta el día del calendario, con su zona horaria")
    func midnight() {
        // 00:30 del 15 en Buenos Aires (03:30 UTC).
        let justAfterMidnight = rielDate(calendar, 2026, 10, 15, 0, 30)
        let beforeMidnight = rielProject("anoche", used: rielDate(calendar, 2026, 10, 14, 23, 59))
        let afterMidnight = rielProject("hoy", used: rielDate(calendar, 2026, 10, 15, 0, 1))
        let order = ordering(now: justAfterMidnight)
        #expect(!order.isActive(beforeMidnight))
        #expect(order.isActive(afterMidnight))
        #expect(order.arrange([beforeMidnight, afterMidnight]).map(\.project.name) == ["hoy", "anoche"])

        // Las 23:00 del 14 en Buenos Aires ya son el 15 en UTC: igual es ayer.
        let lateUTC = rielProject("tarde", used: rielDate(rielCalendar("UTC"), 2026, 10, 15, 2))
        #expect(!order.isActive(lateUTC))
        // Con un calendario en UTC, la misma sesión sí es de hoy.
        let utc = ProjectOrdering(now: rielDate(rielCalendar("UTC"), 2026, 10, 15, 3, 30), calendar: rielCalendar("UTC"))
        #expect(utc.isActive(lateUTC))
    }

    @Test("Al cambiar el día, lo de ayer pasa a apagado sin tocar nada")
    func dayChange() {
        let project = rielProject("ayer", used: rielDate(calendar, 2026, 10, 15, 22))
        #expect(ordering(now: rielDate(calendar, 2026, 10, 15, 23, 59)).group(of: project) == .active)
        #expect(ordering(now: rielDate(calendar, 2026, 10, 16, 0, 0)).group(of: project) == .idle)
    }

    @Test("Un fijado sin actividad sigue arriba, pero atenuado")
    func pinnedIdleStaysOnTopDimmed() throws {
        let pinned = rielProject("fijado", used: lastWeek, pinned: true)
        let active = rielProject("activo", used: today)
        let items = ordering().arrange([active, pinned])
        let first = try #require(items.first)
        #expect(first.project.name == "fijado")
        #expect(first.group == .pinned)
        #expect(!first.isActive)
        #expect(items[1].isActive)
    }

    @Test("«Terminales» va siempre al final, aunque esté prendido o diga fijado")
    func scratchLast() throws {
        var scratch = Project.scratch(home: "/h")
        scratch.branches[0].sessions = [Session(name: "Terminal 1", kind: .shell, createdAt: today)]
        scratch.pinned = true
        let pinned = rielProject("fijado", pinned: true)
        let idle = rielProject("apagado", used: lastWeek)
        let items = ordering().arrange([scratch, idle, pinned])
        #expect(items.map(\.project.name) == ["fijado", "apagado", "Terminales"])
        #expect(items.last?.group == .scratch)
        #expect(items.last?.isActive == true)
    }

    @Test("Mover dentro del grupo: se guarda el orden que se ve y nadie cambia de grupo")
    func moveWithinGroup() {
        let p = rielProject("p", pinned: true)
        let a1 = rielProject("a1", used: today)
        let i1 = rielProject("i1")
        let a2 = rielProject("a2", used: today)
        let a3 = rielProject("a3", used: today)
        let i2 = rielProject("i2")
        let manual = [a1, i1, p, a2, i2, a3, .scratch(home: "/h")]
        let order = ordering()
        #expect(order.arrange(manual).map(\.project.name) == ["p", "a1", "a2", "a3", "i1", "i2", "Terminales"])

        // a3 (tercero de los activos) al principio de los activos.
        let moved = order.moving(manual, in: .active, fromOffsets: [2], toOffset: 0)
        #expect(moved.map(\.name) == ["p", "a3", "a1", "a2", "i1", "i2", "Terminales"])
        #expect(order.arrange(moved).map(\.project.name) == moved.map(\.name))

        // Llevarlo «más allá» del grupo lo deja último del grupo, no entre los apagados.
        let toEnd = order.moving(manual, in: .active, fromOffsets: [0], toOffset: 99)
        #expect(toEnd.map(\.name) == ["p", "a2", "a3", "a1", "i1", "i2", "Terminales"])
        #expect(order.arrange(toEnd).map(\.group) == [.pinned, .active, .active, .active, .idle, .idle, .scratch])

        // Los apagados se mueven entre ellos.
        let idleMoved = order.moving(manual, in: .idle, fromOffsets: [1], toOffset: 0)
        #expect(idleMoved.map(\.name) == ["p", "a1", "a2", "a3", "i2", "i1", "Terminales"])
    }

    @Test("Subir y Bajar: dentro del grupo y sin pasar los bordes")
    func moveByOne() throws {
        let p1 = rielProject("p1", pinned: true)
        let p2 = rielProject("p2", pinned: true)
        let a = rielProject("a", used: today)
        let i = rielProject("i")
        let manual = [a, p1, i, p2]
        let order = ordering()
        #expect(try #require(order.position(of: p2.id, in: manual)) == (1, 2))
        #expect(try #require(order.position(of: a.id, in: manual)) == (0, 1))
        #expect(order.position(of: UUID(), in: manual) == nil)

        let up = try #require(order.moving(manual, id: p2.id, by: -1))
        #expect(up.map(\.name) == ["p2", "p1", "a", "i"])
        #expect(order.moving(manual, id: p2.id, by: 1) == nil) // último de los fijados
        #expect(order.moving(manual, id: a.id, by: -1) == nil) // no sube a los fijados
        #expect(order.moving(manual, id: i.id, by: 1) == nil)
        #expect(order.moving(manual, id: UUID(), by: 1) == nil)
    }

    @Test("Arrastrar en el riel: entre los fijados lo fija ahí, afuera lo desfija, y entre activos y apagados no se cruza")
    func dragInRail() throws {
        let p1 = rielProject("p1", pinned: true)
        let p2 = rielProject("p2", used: today, pinned: true)
        let a1 = rielProject("a1", used: today)
        let a2 = rielProject("a2", used: today)
        let i1 = rielProject("i1")
        let i2 = rielProject("i2")
        let scratch = Project.scratch(home: "/h")
        let manual = [i1, a1, p1, a2, p2, scratch, i2]
        let order = ordering()
        func placed(_ project: Project, pinned: Bool, _ index: Int) -> String {
            let result = order.placing(manual, id: project.id, at: .init(pinned: pinned, index: index))
            let boundary = result.filter { $0.pinned }.count
            return result.prefix(boundary).map(\.name).joined(separator: " ") + " | " + result.dropFirst(boundary).map(\.name).joined(separator: " ")
        }
        // Uno apagado y uno activo, entre los fijados.
        #expect(placed(i2, pinned: true, 0) == "i2 p1 p2 | a1 a2 i1 Terminales")
        #expect(placed(a1, pinned: true, 1) == "p1 a1 p2 | a2 i1 i2 Terminales")
        #expect(placed(a1, pinned: true, 2) == "p1 p2 a1 | a2 i1 i2 Terminales")
        // Un fijado sale a su grupo: p2 se usó hoy y p1 no.
        #expect(placed(p2, pinned: false, 1) == "p1 | a1 p2 a2 i1 i2 Terminales")
        #expect(placed(p1, pinned: false, 2) == "p2 | a1 a2 i1 i2 p1 Terminales")
        // Dentro de su grupo.
        #expect(placed(a1, pinned: false, 1) == "p1 p2 | a2 a1 i1 i2 Terminales")
        #expect(placed(p2, pinned: true, 0) == "p2 p1 | a1 a2 i1 i2 Terminales")
        #expect(placed(i1, pinned: false, 99) == "p1 p2 | a1 a2 i2 i1 Terminales")

        // Los lugares: los fijados y los de su propio grupo, contados sin él.
        func slots(_ project: Project) -> [String] {
            order.slots(for: project.id, in: manual).map { "\($0.pinned ? "fijado" : "suelto") \($0.index)" }
        }
        #expect(slots(a1) == ["fijado 0", "fijado 1", "fijado 2", "suelto 0", "suelto 1"])
        #expect(slots(p1) == ["fijado 0", "fijado 1", "suelto 0", "suelto 1", "suelto 2"])
        #expect(slots(scratch).isEmpty && order.slots(for: UUID(), in: manual).isEmpty)

        // Donde está ahora: ponerlo ahí no cambia nada.
        #expect(order.slot(of: p2.id, in: manual) == .init(pinned: true, index: 1))
        #expect(order.slot(of: i2.id, in: manual) == .init(pinned: false, index: 1))
        #expect(order.slot(of: scratch.id, in: manual) == nil)
        for project in manual where !project.isScratch {
            let slot = try #require(order.slot(of: project.id, in: manual))
            #expect(order.placing(manual, id: project.id, at: slot).map(\.id) == order.arrange(manual).map(\.id), "\(project.name)")
        }
        #expect(order.placing(manual, id: scratch.id, at: .init(pinned: true, index: 0)) == manual)
    }

    @Test("La lista del riel: 56 puntos por proyecto, el divisor después de los fijados y «Fijar acá» si no hay")
    func railPlacement() {
        let normal = RailList.place(pinned: 2, others: 2, dragging: false)
        #expect(normal.rows == [0, 64, 137, 201] && normal.divider == 128 && normal.pinHere == nil && normal.height == 257)
        #expect(RailList.place(pinned: 0, others: 2, dragging: false) == .init(rows: [0, 64], divider: nil, pinHere: nil, height: 120))
        #expect(RailList.place(pinned: 2, others: 0, dragging: false).divider == nil)
        #expect(RailList.place(pinned: 0, others: 0, dragging: false).height == 0)
        // Arrastrando: el lugar del primer fijado mide lo mismo que él, así nada se corre al soltarlo ahí.
        let empty = RailList.place(pinned: 0, others: 2, dragging: true)
        #expect(empty.pinHere == 0 && empty.divider == 64 && empty.rows == [73, 137])
        #expect(RailList.place(pinned: 1, others: 1, dragging: true) == .init(rows: [0, 73], divider: 64, pinHere: nil, height: 129))
    }

    @Test("Los lugares donde cae, de arriba hacia abajo")
    func railPlaces() {
        let p1 = rielProject("p1", pinned: true)
        let a1 = rielProject("a1", used: today)
        let a2 = rielProject("a2", used: today)
        let i1 = rielProject("i1")
        let i2 = rielProject("i2")
        let manual = [p1, a1, a2, i1, i2]
        func ys(_ project: Project, _ projects: [Project]) -> [CGFloat] {
            RailList.places(for: project.id, in: projects, by: ordering()).map(\.y)
        }
        // Dos lugares entre los fijados; después, los de su grupo, que en los apagados van debajo de los activos.
        #expect(ys(a1, manual) == [0, 64, 73, 137])
        #expect(ys(i2, manual) == [0, 64, 201, 265])
        // El único fijado: su lugar, o el de «Fijar acá» si se va.
        #expect(ys(p1, manual) == [0, 201, 265, 329])
        #expect(ys(a1, [a1, a2]) == [0, 73, 137])
    }

    /// Por dónde va cayendo un proyecto del riel al arrastrarlo de a un punto, y a qué distancia cambia.
    private func drag(_ project: Project, by distance: CGFloat, in projects: [Project]) throws -> [(slot: String, at: CGFloat)] {
        let places = RailList.places(for: project.id, in: projects, by: ordering())
        let home = try #require(ordering().slot(of: project.id, in: projects)), shift = RailList.shift(home: home, among: places)
        let start = try #require(places.first { $0.slot == home }).y - shift
        var current = home, seen: [(slot: String, at: CGFloat)] = []
        for step in 0...Int(abs(distance)) {
            let moved = distance < 0 ? -CGFloat(step) : CGFloat(step)
            let slot = RailList.slot(at: start + moved, home: home, current: current, shift: shift, among: places)
            if slot != current || step == 0 { seen.append(("\(slot.pinned ? "fijado" : "suelto") \(slot.index)", moved)) }
            current = slot
        }
        return seen
    }

    @Test("Cambia de lugar recién a medio lugar de donde estaba, y pasa por todos en orden, con y sin fijados", arguments: [0, 1, 2])
    func railSlots(pinned: Int) throws {
        let projects = (0..<pinned).map { rielProject("p\($0)", pinned: true) } + (0..<5).map { rielProject("a\($0)", used: today) }
        #expect(RailList.shift(home: .init(pinned: false, index: 0), among: RailList.places(for: projects[pinned].id, in: projects, by: ordering()))
            == (pinned == 0 ? 73 : 0))
        for index in 0..<5 {
            let up = try drag(projects[pinned + index], by: -600, in: projects), down = try drag(projects[pinned + index], by: 600, in: projects)
            #expect(up.map(\.slot) == (0...index).reversed().map { "suelto \($0)" } + (0...pinned).reversed().map { "fijado \($0)" }, "\(up)")
            #expect(down.map(\.slot) == (index..<5).map { "suelto \($0)" }, "\(down)")
            for steps in [up, down] where steps.count > 1 { #expect(abs(steps[1].at) >= 32, "\(index): \(steps)") }
        }
        // Con «Fijar acá» arriba, alcanza con que el ícono la tape por la mitad.
        if pinned == 0 { #expect(try drag(projects[3], by: -600, in: projects).last!.at > -192) }
    }

    @Test("Lo fija o lo desfija el lado del divisor, no el lugar más cercano: sobre los activos nunca queda fijado")
    func railDividerDecides() throws {
        let pinned = rielProject("fijado", pinned: true), idle = rielProject("apagado")
        let projects = [pinned] + (0..<8).map { rielProject("a\($0)", used: today) } + [idle]
        // Los activos empiezan en 73 (en 137 mientras el de arriba sigue contando como fijado).
        let out = try drag(pinned, by: 700, in: projects)
        #expect(out.map(\.slot) == ["fijado 0", "suelto 0", "suelto 1"] && (28...64).contains(out[1].at), "\(out)")
        let start: CGFloat = 73 + 8 * 64
        let up = try drag(idle, by: -600, in: projects)
        #expect(up.map(\.slot) == ["suelto 0", "fijado 1", "fijado 0"], "\(up)")
        #expect(start + up[1].at < 64 - 28, "\(up)")
        // El último fijado baja, y el primero de los activos sube: los dos piden el mismo movimiento.
        #expect(try drag(projects[1], by: -600, in: projects)[1].at == -38)
    }

    @Test("Fijar lo deja último de los fijados; desfijarlo, primero de su grupo")
    func pinAndUnpin() throws {
        let p1 = rielProject("p1", pinned: true)
        let a1 = rielProject("a1", used: today)
        let a2 = rielProject("a2", used: today)
        let i1 = rielProject("i1")
        let i2 = rielProject("i2")
        let manual = [i1, a1, p1, i2, a2, .scratch(home: "/h")]
        let order = ordering()

        let pinnedIdle = order.pinning(manual, id: i2.id, pinned: true)
        #expect(pinnedIdle.map(\.name) == ["p1", "i2", "a1", "a2", "i1", "Terminales"])
        #expect(pinnedIdle.first { $0.id == i2.id }?.pinned == true)
        #expect(order.arrange(pinnedIdle).map(\.project.name) == pinnedIdle.map(\.name))

        let unpinned = order.pinning(pinnedIdle, id: p1.id, pinned: false)
        #expect(unpinned.map(\.name) == ["i2", "p1", "a1", "a2", "i1", "Terminales"])
        // p1 no tiene actividad: pasa a ser el primero de los apagados.
        #expect(order.arrange(unpinned).map(\.project.name) == ["i2", "a1", "a2", "p1", "i1", "Terminales"])

        let unpinnedActive = order.pinning(order.pinning(manual, id: a2.id, pinned: true), id: a2.id, pinned: false)
        #expect(order.arrange(unpinnedActive).map(\.project.name) == ["p1", "a2", "a1", "i1", "i2", "Terminales"])

        // «Terminales» no se fija, y un id desconocido no cambia nada.
        let scratchId = try #require(manual.last?.id)
        #expect(order.pinning(manual, id: scratchId, pinned: true) == manual)
        #expect(order.pinning(manual, id: UUID(), pinned: true) == manual)
    }

    @Test("«pinned» se guarda, y un state.json viejo sin el campo carga igual")
    func pinnedPersistence() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let project = Project(name: "fijado", path: "/repo", pinned: true)
        let decoded = try decoder.decode(Project.self, from: encoder.encode(project))
        #expect(decoded.pinned)
        #expect(decoded == project)

        let legacy = """
        {"id": "11111111-1111-1111-1111-111111111111", "name": "viejo", "path": "/repo", "branches": [], "isScratch": false}
        """
        let old = try decoder.decode(Project.self, from: Data(legacy.utf8))
        #expect(!old.pinned)
        #expect(old.name == "viejo")
    }
}
