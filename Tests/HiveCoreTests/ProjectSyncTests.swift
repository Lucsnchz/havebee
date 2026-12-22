import Foundation
import Testing
@testable import HiveCore

@Suite("Sincronización: el reloj y la mezcla por campo")
struct SyncDocumentTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("El reloj siempre sube: aunque la hora vuelva atrás y después de ver uno de otra computadora")
    func clock() {
        var clock = SyncClock(device: "a")
        let first = clock.tick(now: t0)
        let second = clock.tick(now: t0.addingTimeInterval(-60))
        #expect(second > first && second.time == first.time && second.counter == 1)
        clock.observe(SyncStamp(time: first.time + 5_000, counter: 7, device: "b"), now: t0)
        let third = clock.tick(now: t0)
        #expect(third > SyncStamp(time: first.time + 5_000, counter: 7, device: "b"))
        // Uno adelantado más de un día no arrastra al de acá.
        clock.observe(SyncStamp(time: first.time + 3 * 86_400_000, counter: 0, device: "c"), now: t0)
        #expect(clock.tick(now: t0).time == first.time + 5_000)
    }

    @Test("Un cambio con la hora muy en el futuro no entra; uno apenas adelantado sí, y el lejano entra cuando llega su hora")
    func futureStamps() {
        var a = SyncClock(device: "a")
        var mine = SyncDocument()
        mine.set(["name": "tienda"], clock: &a, now: t0)
        let year3000 = SyncDocument(fields: [
            "name": .init(value: "robada", at: SyncStamp(time: 32_503_680_000_000, counter: 0, device: "x")),
            "color": .init(value: "red", at: SyncStamp(time: 32_503_680_000_000, counter: 0, device: "x")),
        ])
        #expect(mine.merged(with: year3000, now: t0).values == ["name": "tienda"])
        let ahead = SyncDocument(fields: [
            "name": .init(value: "Tienda", at: SyncStamp(time: SyncClock.millis(t0) + 3_600_000, counter: 0, device: "b")),
        ])
        #expect(mine.merged(with: ahead, now: t0).values == ["name": "Tienda"])
        let twoDays = SyncDocument(fields: [
            "name": .init(value: "Más tarde", at: SyncStamp(time: SyncClock.millis(t0) + 2 * 86_400_000, counter: 0, device: "b")),
        ])
        #expect(mine.merged(with: twoDays, now: t0).values == ["name": "tienda"])
        #expect(mine.merged(with: twoDays, now: t0.addingTimeInterval(86_400 + 1)).values == ["name": "Más tarde"])
    }

    @Test("Se juntan campos distintos; en el mismo campo gana el último; da igual el orden")
    func merges() {
        var a = SyncClock(device: "a")
        var b = SyncClock(device: "b")
        var base = SyncDocument()
        base.set(["name": "tienda", "color": "blue"], clock: &a, now: t0)
        var office = base
        var house = base
        office.set(["name": "Tienda"], clock: &a, now: t0.addingTimeInterval(10))
        house.set(["color": "green"], clock: &b, now: t0.addingTimeInterval(5))
        house.set(["name": "tienda-vieja"], clock: &b, now: t0.addingTimeInterval(2))

        let merged = office.merged(with: house)
        #expect(merged.values == ["name": "Tienda", "color": "green"])
        #expect(house.merged(with: office) == merged)
        #expect(merged.merged(with: merged) == merged && merged.merged(with: office) == merged)
    }

    @Test("Solo los campos que cambian toman reloj nuevo, y los de una sola vez no se pisan")
    func sets() {
        var clock = SyncClock(device: "a")
        var document = SyncDocument()
        #expect(document.set(["name": "x", "branch/1/worktree": "~/Herd/x"], clock: &clock, now: t0))
        let stamp = document.fields["name"]?.at
        #expect(!document.set(["name": "x"], clock: &clock, now: t0.addingTimeInterval(1)))
        #expect(document.fields["name"]?.at == stamp)
        #expect(!document.set(["branch/1/worktree": "~/Code/x"], clock: &clock, now: t0, once: ProjectSync.isSetOnce))
        #expect(document.values["branch/1/worktree"] == "~/Herd/x")
    }

    @Test("Lo borrado hace más de 90 días se saca del todo; lo reciente queda")
    func compacts() throws {
        var clock = SyncClock(device: "a")
        var document = SyncDocument()
        document.set(["session/viejo/name": "a", "session/viejo/removed": true, "session/nuevo/name": "b"], clock: &clock, now: t0)
        document.set(["session/nuevo/removed": true], clock: &clock, now: t0.addingTimeInterval(80 * 86_400))
        document.compact(now: t0.addingTimeInterval(91 * 86_400))
        #expect(Set(document.fields.keys) == ["session/nuevo/name", "session/nuevo/removed"])
        #expect(try SyncDocument.decode(document.encoded()) == document)
    }
}

@Suite("Sincronización: un proyecto como campos")
struct ProjectSyncTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let office = "00000000-0000-0000-0000-00000000000a"
    let house = "00000000-0000-0000-0000-00000000000b"

    func sample(home: String = "/Users/ana") -> Project {
        let session = Session(name: "Arreglar el checkout", kind: .claude, createdAt: t0, agentSessionId: "conv-1",
                              lastLaunchedAt: t0, lastMessage: "Listo", lastActivityAt: t0.addingTimeInterval(60), autoNamed: false,
                              recoveredDraft: "borrador local")
        let shell = Session(name: "Terminal", kind: .shell, createdAt: t0, archivedAt: t0.addingTimeInterval(3600))
        var feature = Branch(name: "checkout", mode: .worktree, worktreePath: "\(home)/Herd/tienda-checkout", sessions: [session], color: .green)
        feature.herdSite = "tienda-checkout"
        let main = Branch(name: "main", mode: .main, sessions: [shell])
        return Project(name: "tienda", path: "\(home)/Herd/tienda", branches: [main, feature], color: .amber,
                       icon: .image("\(home)/Herd/tienda/public/logo.png"),
                       commands: [ProjectCommand(name: "Dev", command: "npm run dev"), ProjectCommand(name: "Tests", command: "php artisan test")],
                       pinned: true)
    }

    func values(_ project: Project, home: String = "/Users/ana", device: String? = nil) -> [String: JSONValue] {
        ProjectSync.values(of: project, remotes: ["git@gitlab.com:ana/tienda.git"], home: home, device: device ?? office)
    }

    @Test("Ida y vuelta: lo que viaja llega igual, y lo de cada computadora no viaja")
    func roundTrip() throws {
        let project = sample()
        let fields = values(project)
        #expect(fields["icon"] == ["type": "repo", "value": "public/logo.png"])
        #expect(fields["branch/\(project.branches[1].id.uuidString.lowercased())/worktree"] == "~/Herd/tienda-checkout")
        #expect(!fields.values.contains("borrador local") && !fields.values.contains("tienda-checkout"))

        // En la misma computadora, aplicar lo propio no cambia nada.
        #expect(ProjectSync.apply(fields, to: project, id: project.id, path: project.path, home: "/Users/ana", device: office) == project)

        // En otra, con otro usuario: las rutas pasan a su carpeta personal y lo local queda vacío.
        let there = try #require(ProjectSync.apply(fields, to: nil, id: project.id, path: "/Users/beto/Herd/tienda",
                                                   home: "/Users/beto", device: house))
        #expect(there.name == "tienda" && there.color == .amber && there.pinned && there.commands == project.commands)
        #expect(there.icon == .image("/Users/beto/Herd/tienda/public/logo.png"))
        #expect(there.branches.map(\.name) == ["main", "checkout"])
        #expect(there.branches[1].worktreePath == "/Users/beto/Herd/tienda-checkout" && there.branches[1].herdSite == nil)
        let session = there.branches[1].sessions[0]
        #expect(session.name == "Arreglar el checkout" && session.agentSessionId == "conv-1" && session.lastMessage == "Listo")
        #expect(session.lastActivityAt == t0.addingTimeInterval(60) && session.autoNamed == false && session.createdAt == t0)
        #expect(session.elsewhere == office && session.recoveredDraft == nil && session.lastLaunchedAt == nil)
        #expect(there.branches[0].sessions[0].archivedAt == t0.addingTimeInterval(3600))
        // Y lo que escribe la otra dice que la sesión sigue viviendo en la primera.
        #expect(values(there, home: "/Users/beto", device: house)["session/\(session.id.uuidString.lowercased())/home"] == .string(office))
    }

    @Test("Una segunda opinión viaja como tal: en la otra queda en solo lectura, y nada de lo que falte o llegue roto se lo saca")
    func secondOpinions() throws {
        var project = sample()
        let original = project.branches[0].sessions[0].id
        project.branches[1].sessions[0].start = SessionStart(prompt: "PEDIDO", model: "opus", permissions: .readOnly, secondOpinionOf: original)
        let key = "session/\(project.branches[1].sessions[0].id.uuidString.lowercased())/opinionOf"
        let fields = values(project)
        #expect(fields[key] == .string(original.uuidString.lowercased()))
        #expect(fields.keys.filter { $0.hasSuffix("/opinionOf") } == [key] && !fields.values.contains("PEDIDO"))
        func start(_ fields: [String: JSONValue], to local: Project?) throws -> SessionStart? {
            try #require(ProjectSync.apply(fields, to: local, id: project.id, path: "/Users/beto/Herd/tienda", home: "/Users/beto",
                                           device: house)).branches[1].sessions[0].start
        }
        #expect(try start(fields, to: nil) == SessionStart(permissions: .readOnly, secondOpinionOf: original))
        for broken: JSONValue in [.string("x"), .number(7), .null, .object(["id": .string("x")])] {
            #expect(try start(fields.merging([key: broken]) { $1 }, to: nil) == SessionStart(permissions: .readOnly, secondOpinionOf: SessionStart.unknownOriginal))
            // La que ya sabía de cuál es no lo pierde.
            #expect(try start(fields.merging([key: broken]) { $1 }, to: project) == project.branches[1].sessions[0].start)
        }
        var missing = fields
        missing[key] = nil
        #expect(try start(missing, to: project) == project.branches[1].sessions[0].start)
        #expect(try start(missing, to: nil) == nil)

        // La 0.1.4 no conoce el campo: escribe lo suyo sin él y no lo borra del documento.
        var clock = SyncClock(device: house)
        var document = SyncDocument()
        document.set(fields, clock: &clock, now: t0)
        missing["name"] = "Tienda"
        document.set(missing, clock: &clock, now: t0.addingTimeInterval(1), once: ProjectSync.isSetOnce)
        #expect(document.values["name"] == "Tienda" && document.values[key] == fields[key])
        // Al actualizarla, lo toma de ahí; y una computadora que no sabe de cuál es no pisa a la que sí.
        let old = try #require(ProjectSync.apply(missing, to: nil, id: project.id, path: project.path, home: "/Users/ana", device: house))
        #expect(ProjectSync.applyOpinions(document.values, to: old).branches[1].sessions[0].start == SessionStart(permissions: .readOnly, secondOpinionOf: original))
        #expect(!document.set([key: .string(SessionStart.unknownOriginal.uuidString)], clock: &clock, now: t0, once: ProjectSync.isSetOnce))
    }

    @Test("Cambios a la vez en dos computadoras: quedan los dos y las dos terminan iguales")
    func converges() throws {
        var project = sample()
        var clockA = SyncClock(device: office)
        var clockB = SyncClock(device: house)
        var base = SyncDocument()
        base.set(values(project), clock: &clockA, now: t0)
        var there = try #require(ProjectSync.apply(base.values, to: nil, id: project.id, path: "/Users/beto/Herd/tienda",
                                                   home: "/Users/beto", device: house))

        // Oficina: cambia el nombre y suma una sesión. Casa: cambia el color y archiva la terminal.
        project.name = "Tienda"
        project.branches[1].sessions.append(Session(name: "Codex", kind: .codex, createdAt: t0))
        var docA = base
        docA.set(values(project), clock: &clockA, now: t0.addingTimeInterval(20))
        there.color = .purple
        there.branches[0].sessions[0].archivedAt = nil
        var docB = base
        docB.set(values(there, home: "/Users/beto", device: house), clock: &clockB, now: t0.addingTimeInterval(10),
                 once: ProjectSync.isSetOnce)

        let merged = docA.merged(with: docB)
        let a = try #require(ProjectSync.apply(merged.values, to: project, id: project.id, path: project.path, home: "/Users/ana", device: office))
        let b = try #require(ProjectSync.apply(merged.values, to: there, id: project.id, path: there.path, home: "/Users/beto", device: house))
        #expect(a.name == "Tienda" && a.color == .purple && a.branches[0].sessions[0].archivedAt == nil)
        #expect(a.branches[1].sessions.map(\.name) == ["Arreglar el checkout", "Codex"])
        #expect(b.name == a.name && b.color == a.color && b.branches.map { $0.sessions.map(\.id) } == a.branches.map { $0.sessions.map(\.id) })
        // Cada una mantiene su carpeta.
        #expect(b.branches[1].worktreePath == "/Users/beto/Herd/tienda-checkout" && a.branches[1].worktreePath == "/Users/ana/Herd/tienda-checkout")
        // Y escribir de nuevo no cambia nada: no se pisan.
        var again = merged
        #expect(!again.set(values(a), clock: &clockA, now: t0.addingTimeInterval(30), once: ProjectSync.isSetOnce))
        #expect(!again.set(values(b, home: "/Users/beto", device: house), clock: &clockB, now: t0.addingTimeInterval(30),
                           once: ProjectSync.isSetOnce))
    }

    @Test("El orden de las pestañas viaja; una versión anterior no lo borra y volver al orden por rama sí")
    func tabs() throws {
        var project = sample()
        let shell = project.branches[0].sessions[0].id, claude = project.branches[1].sessions[0].id
        project.branches[0].sessions[0].archivedAt = nil
        #expect(!values(project).keys.contains { $0.hasSuffix("/tab") || $0 == "manualTabs" }) // sin un orden a mano no se manda nada
        project = ProjectTabs.moving(project, tab: claude, to: 0)
        var clock = SyncClock(device: office)
        var document = SyncDocument()
        document.set(values(project), clock: &clock, now: t0)

        var there = try #require(ProjectSync.apply(document.values, to: nil, id: project.id, path: "/Users/beto/Herd/tienda",
                                                   home: "/Users/beto", device: house))
        #expect(ProjectTabs.make(there).tabs.map(\.id) == [claude, shell])

        // Una versión anterior no conoce los campos: escribe lo suyo y el orden sigue en la cuenta.
        let old = values(there, home: "/Users/beto", device: house).filter { !$0.key.hasSuffix("/tab") && $0.key != "manualTabs" }
        document.set(old.merging(["name": "Tienda"]) { $1 }, clock: &clock, now: t0.addingTimeInterval(1), once: ProjectSync.isSetOnce)
        #expect(ProjectSync.applyTabs(document.values, to: ProjectTabs.byBranch(there)) == there)

        // Volver al orden por rama se escribe, y llega.
        there = ProjectTabs.byBranch(there)
        let reset = ProjectSync.tabsReset(of: there, in: document.values)
        #expect(reset == ["manualTabs": false])
        document.set(reset, clock: &clock, now: t0.addingTimeInterval(2))
        let back = try #require(ProjectSync.apply(document.values, to: project, id: project.id, path: project.path, home: "/Users/ana", device: office))
        #expect(!ProjectTabs.hasManualOrder(back) && ProjectSync.tabsReset(of: back, in: document.values).isEmpty)

        // Una computadora sin ninguna de esas sesiones (al salir de la cuenta se quitan las de las otras) no decide.
        document.set(["manualTabs": true], clock: &clock, now: t0.addingTimeInterval(3))
        var empty = back
        for index in empty.branches.indices { empty.branches[index].sessions = [] }
        #expect(ProjectSync.tabsReset(of: empty, in: document.values).isEmpty)
    }

    /// Una computadora con el proyecto, su reloj y su documento, para probar cambios sin red.
    struct Mac {
        var project: Project
        var clock: SyncClock
        var document = SyncDocument()
        let device: String

        var tabs: [String] { ProjectTabs.make(project).tabs.map(\.session.name) }

        mutating func add(_ name: String, branch: Int) {
            var projects = [project]
            let order = projects.takeTabOrder(in: project.id)
            projects[0].branches[branch].sessions.append(Session(name: name, kind: .claude, createdAt: .reference, tabOrder: order))
            project = projects[0]
        }

        /// Anota lo suyo, como antes de cada pasada.
        mutating func capture(now: Date) {
            document.set(ProjectSync.values(of: project, remotes: [], home: "/Users/ana", device: device)
                .merging(ProjectSync.tabsReset(of: project, in: document.values)) { $1 }, clock: &clock, now: now, once: ProjectSync.isSetOnce)
        }

        /// Se juntan: las dos anotan lo suyo y toman lo de la otra.
        static func sync(_ a: inout Mac, _ b: inout Mac, now: Date) {
            a.capture(now: now)
            b.capture(now: now)
            let merged = a.document.merged(with: b.document)
            a.take(merged, now: now)
            b.take(merged, now: now)
        }

        private mutating func take(_ merged: SyncDocument, now: Date) {
            clock.observe(merged, now: now)
            document = merged
            project = ProjectSync.apply(merged.values, to: project, id: project.id, path: project.path, home: "/Users/ana", device: device)!
        }
    }

    func twoMacs() -> (Mac, Mac) {
        func session(_ name: String) -> Session { Session(name: name, kind: .claude, createdAt: t0) }
        let project = Project(name: "tienda", path: "/Users/ana/Herd/tienda", branches: [
            Branch(name: "main", mode: .main, sessions: ["A", "B", "C"].map(session)),
            Branch(name: "checkout", mode: .worktree, worktreePath: "/Users/ana/Herd/tienda-checkout", sessions: ["X", "Y"].map(session)),
        ])
        return (Mac(project: project, clock: SyncClock(device: office), device: office),
                Mac(project: project, clock: SyncClock(device: house), device: house))
    }

    @Test("Volver al orden por rama en una mientras la otra, sin red, crea una sesión: queda en su rama y no primera")
    func resetsWhileAdding() {
        var (a, b) = twoMacs()
        a.project = ProjectTabs.moving(a.project, tab: a.project.branches[1].sessions[0].id, to: 0)
        Mac.sync(&a, &b, now: t0)
        #expect(a.tabs == ["X", "A", "B", "C", "Y"] && b.tabs == a.tabs)

        a.project = ProjectTabs.byBranch(a.project)
        b.add("Nueva", branch: 1)
        #expect(b.tabs.last == "Nueva")
        Mac.sync(&a, &b, now: t0.addingTimeInterval(10))
        for mac in [a, b] { #expect(mac.tabs == ["A", "B", "C", "X", "Y", "Nueva"] && !ProjectTabs.hasManualOrder(mac.project)) }

        // Y al ordenar de nuevo, los números viejos que quedaron en la cuenta no molestan.
        b.project = ProjectTabs.moving(b.project, tab: b.project.branches[1].sessions[2].id, to: 1)
        Mac.sync(&a, &b, now: t0.addingTimeInterval(20))
        for mac in [a, b] { #expect(mac.tabs == ["A", "Nueva", "B", "C", "X", "Y"]) }
    }

    @Test("Dos computadoras con cambios al azar, casi siempre sin red: terminan iguales y una sesión nueva siempre queda última")
    func randomTabs() {
        /// Siempre los mismos números, para que una falla se repita.
        struct Dice: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return state ^ (state >> 32)
            }
        }
        for seed in 0..<60 {
            var dice = Dice(state: UInt64(seed))
            var (a, b) = twoMacs()
            for step in 0..<40 {
                let now = t0.addingTimeInterval(Double(step) * 10)
                var mac = Bool.random(using: &dice) ? a : b
                let isA = mac.device == a.device
                let sessions = mac.project.allSessions
                switch Int.random(in: 0..<12, using: &dice) {
                case 0...4:
                    guard let tab = ProjectTabs.make(mac.project).tabs.randomElement(using: &dice) else { continue }
                    mac.project = ProjectTabs.moving(mac.project, tab: tab.id, to: Int.random(in: 0..<sessions.count, using: &dice))
                case 5, 6:
                    mac.add("N\(step)", branch: Int.random(in: 0...1, using: &dice))
                    if ProjectTabs.hasManualOrder(mac.project) { #expect(mac.tabs.last == "N\(step)", "semilla \(seed)") }
                case 7, 8:
                    let id = sessions.randomElement(using: &dice)!.id
                    var projects = [mac.project]
                    projects.updateSession(id) { $0.archivedAt = $0.isArchived ? nil : t0 }
                    mac.project = projects[0]
                case 9: mac.project = ProjectTabs.byBranch(mac.project)
                default:
                    Mac.sync(&a, &b, now: now)
                    #expect(a.tabs == b.tabs && ProjectTabs.hasManualOrder(a.project) == ProjectTabs.hasManualOrder(b.project), "semilla \(seed)")
                    continue
                }
                if isA { a = mac } else { b = mac }
            }
        }
    }

    @Test("Lo que se borra en una se borra en la otra, y lo que esta no conoce no se marca como borrado")
    func removes() throws {
        let original = sample()
        var project = original
        var clock = SyncClock(device: office)
        var document = SyncDocument()
        document.set(values(project), clock: &clock, now: t0)
        let before = ProjectSync.entities(in: values(project))

        let gone = project.branches[1].sessions.removeFirst()
        project.commands.removeLast()
        let removed = before.subtracting(ProjectSync.entities(in: values(project)))
        #expect(removed.count == 2 && removed.contains("session/\(gone.id.uuidString.lowercased())/"))
        document.set(values(project).merging(ProjectSync.removals(removed)) { $1 }, clock: &clock, now: t0.addingTimeInterval(1))

        let there = try #require(ProjectSync.apply(document.values, to: original, id: project.id, path: project.path, home: "/Users/ana", device: house))
        #expect(there.branches.flatMap(\.sessions).count == 1 && there.commands.count == 1)

        // Una sesión de un tipo nuevo, que esta versión no conoce: no aparece, y como nunca estuvo, no se borra.
        let future = "session/\(UUID().uuidString.lowercased())/"
        var newer = document
        newer.set([future + "branch": .string(project.branches[0].id.uuidString.lowercased()), future + "kind": "copiloto",
                   future + "name": "Del futuro"], clock: &clock, now: t0.addingTimeInterval(2))
        let applied = try #require(ProjectSync.apply(newer.values, to: there, id: project.id, path: project.path, home: "/Users/ana", device: house))
        #expect(applied.branches.flatMap(\.sessions).count == 1)
        #expect(ProjectSync.entities(in: values(applied)).contains(future) == false)

        // El proyecto entero.
        newer.set(["removed": true], clock: &clock, now: t0.addingTimeInterval(3))
        #expect(ProjectSync.apply(newer.values, to: applied, id: project.id, path: project.path, home: "/Users/ana", device: house) == nil)
    }

    @Test("Lo recién creado acá que todavía no viajó se conserva al aplicar lo que llega")
    func keepsUnsynced() throws {
        let project = sample()
        var clock = SyncClock(device: office)
        var document = SyncDocument()
        document.set(values(project), clock: &clock, now: t0)
        var local = project
        local.branches.append(Branch(name: "nueva", mode: .main))
        local.branches[0].sessions.append(Session(name: "Recién", kind: .claude, createdAt: t0))
        local.commands.append(ProjectCommand(name: "Build", command: "npm run build"))
        let applied = try #require(ProjectSync.apply(document.values, to: local, id: project.id, path: project.path, home: "/Users/ana", device: office))
        #expect(applied == local)
    }

    @Test("Íconos: una imagen elegida a mano fuera del repo no viaja y no pisa la de la otra")
    func icons() {
        var project = sample()
        project.icon = .image("/Users/ana/Pictures/mio.png")
        #expect(values(project)["icon"] == nil)
        project.icon = .emoji("🛒")
        #expect(values(project)["icon"] == ["type": "emoji", "value": "🛒"])
        #expect(ProjectSync.icon(from: ["type": "repo", "value": "../../.ssh/id"], projectPath: "/x") == nil)
        project.icon = nil
        #expect(values(project)["icon"] == .null)
    }

    @Test("Rutas: lo de tu carpeta personal va como ~/, lo de afuera queda igual")
    func paths() {
        #expect(ProjectSync.relative("/Users/ana/Herd/x", home: "/Users/ana") == "~/Herd/x")
        #expect(ProjectSync.relative("/Users/ana", home: "/Users/ana/") == "~")
        #expect(ProjectSync.relative("/Volumes/Code/x", home: "/Users/ana") == "/Volumes/Code/x")
        #expect(ProjectSync.relative("/Users/anabel/x", home: "/Users/ana") == "/Users/anabel/x")
        #expect(ProjectSync.absolute("~/Herd/x", home: "/Users/beto") == "/Users/beto/Herd/x")
        #expect(ProjectSync.absolute("/Volumes/Code/x", home: "/Users/beto") == "/Volumes/Code/x")
    }
}

@Suite("Sincronización: juntar el mismo repo de dos computadoras")
struct ProjectFoldTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let office = "00000000-0000-0000-0000-00000000000a"
    let house = "00000000-0000-0000-0000-00000000000b"

    func install(home: String, worktree: String, session: String, command: String) -> Project {
        let main = Branch(name: "main", mode: .main, sessions: [Session(name: session, kind: .claude, createdAt: t0)])
        let feature = Branch(name: worktree, mode: .worktree, worktreePath: "\(home)/Herd/tienda-\(worktree)")
        return Project(name: "tienda", path: "\(home)/Herd/tienda", branches: [main, feature], color: .amber,
                       commands: [ProjectCommand(name: "Dev", command: "npm run dev"), ProjectCommand(name: command, command: command)])
    }

    @Test("Se reconoce por el remoto, aunque esté escrito distinto, y «Terminales» con «Terminales»")
    func matches() {
        let a = ProjectSync.matchKeys(["remotes": ["git@gitlab.com:ana/tienda.git"]])
        let b = ProjectSync.matchKeys(["remotes": ["https://gitlab.com/ana/tienda"]])
        #expect(!a.isEmpty && !a.isDisjoint(with: b))
        #expect(ProjectSync.matchKeys(["remotes": [], "scratch": true]) == ["scratch"])
        #expect(ProjectSync.matchKeys(["remotes": []]).isEmpty)
    }

    @Test("Juntar: la rama main queda una con las sesiones de las dos, lo distinto se suma y los comandos no se duplican")
    func folds() throws {
        let ana = install(home: "/Users/ana", worktree: "checkout", session: "Oficina", command: "Tests")
        let beto = install(home: "/Users/beto", worktree: "pagos", session: "Casa", command: "Build")
        let remotes = ["git@gitlab.com:ana/tienda.git"]
        let target = ProjectSync.values(of: ana, remotes: remotes, home: "/Users/ana", device: office)
        let source = ProjectSync.values(of: beto, remotes: remotes, home: "/Users/beto", device: house)

        var clock = SyncClock(device: house)
        var document = SyncDocument()
        document.set(target, clock: &clock, now: t0)
        document.set(ProjectSync.fold(source, into: target), clock: &clock, now: t0, once: ProjectSync.isSetOnce)
        let merged = document.values

        // En la oficina: el proyecto suma la rama «pagos» (ausente acá), la sesión de casa y el comando Build.
        let there = try #require(ProjectSync.apply(merged, to: ana, id: ana.id, path: ana.path, home: "/Users/ana", device: office,
                                                   exists: { $0.contains("checkout") }))
        #expect(there.branches.map(\.name) == ["main", "checkout", "pagos"])
        #expect(there.branches[0].sessions.map(\.name) == ["Oficina", "Casa"])
        #expect(there.branches[0].sessions[1].elsewhere == house)
        #expect(there.branches[2].absent == true && there.branches[2].worktreePath == "/Users/ana/Herd/tienda-pagos")
        #expect(there.commands.map(\.name) == ["Dev", "Tests", "Build"])

        // En casa: el proyecto local pasa al id de la oficina, su main al main de allá, y no pierde nada.
        let adopted = ProjectSync.adopt(beto, into: ana.id, target: merged, home: "/Users/beto", device: house)
        #expect(adopted.id == ana.id && adopted.path == beto.path)
        #expect(adopted.branches[0].id == ana.branches[0].id && adopted.branches[1].id == beto.branches[1].id)
        let here = try #require(ProjectSync.apply(merged, to: adopted, id: ana.id, path: beto.path, home: "/Users/beto", device: house,
                                                  exists: { $0.contains("pagos") }))
        #expect(here.branches.map(\.id) == there.branches.map(\.id))
        #expect(here.branches[0].sessions.map(\.id) == there.branches[0].sessions.map(\.id))
        #expect(here.branches[1].absent == true && here.branches[2].absent == nil)
        #expect(here.branches[2].worktreePath == "/Users/beto/Herd/tienda-pagos")
        #expect(here.commands.map(\.id) == there.commands.map(\.id))
        // Las dos escriben lo mismo: no queda nada por subir.
        let pending = ProjectSync.values(of: here, remotes: remotes, home: "/Users/beto", device: house)
            .filter { merged[$0.key] != $0.value && !ProjectSync.isSetOnce($0.key, merged[$0.key] ?? .null) }
        #expect(pending.isEmpty)
        #expect(!document.set(ProjectSync.values(of: here, remotes: remotes, home: "/Users/beto", device: house), clock: &clock,
                              now: t0.addingTimeInterval(1), once: ProjectSync.isSetOnce))
    }

    @Test("Juntar: queda el orden de pestañas del que queda y las que se suman van al final, en el orden que tenían",
          arguments: [true, false], [true, false])
    func foldsTabs(targetSorted: Bool, sourceSorted: Bool) throws {
        func project(_ names: String, sorted: Bool) -> Project {
            let sessions = names.map { Session(name: String($0), kind: .claude, createdAt: t0) }
            var project = Project(name: "tienda", path: "/Users/ana/Herd/tienda", branches: [Branch(name: "main", mode: .main, sessions: sessions)])
            if sorted { project = ProjectTabs.moving(project, tab: sessions.last!.id, to: 0) }
            return project
        }
        let kept = project("ABC", sorted: targetSorted), other = project("XYZ", sorted: sourceSorted)
        let target = ProjectSync.values(of: kept, remotes: [], home: "/Users/ana", device: office)
        let source = ProjectSync.values(of: other, remotes: [], home: "/Users/ana", device: house)
        var clock = SyncClock(device: house)
        var document = SyncDocument()
        document.set(target, clock: &clock, now: t0)
        document.set(ProjectSync.fold(source, into: target), clock: &clock, now: t0, once: ProjectSync.isSetOnce)

        let expected = (targetSorted ? "CAB" : "ABC") + (targetSorted && sourceSorted ? "ZXY" : "XYZ")
        for local in [kept, ProjectSync.adopt(other, into: kept.id, target: document.values, home: "/Users/ana", device: house)] {
            let merged = try #require(ProjectSync.apply(document.values, to: local, id: kept.id, path: kept.path, home: "/Users/ana", device: office))
            #expect(ProjectTabs.make(merged).tabs.map(\.session.name).joined() == expected)
            #expect(ProjectTabs.hasManualOrder(merged) == targetSorted)
        }
    }

    @Test("Siempre queda el mismo de los dos, se mire desde donde se mire")
    func keepsOne() {
        let a = UUID(uuidString: "10000000-0000-0000-0000-000000000000")!
        let b = UUID(uuidString: "20000000-0000-0000-0000-000000000000")!
        #expect(ProjectSync.keeps(a, over: b) && !ProjectSync.keeps(b, over: a))
    }
}

@Suite("Ramas que llegaron de otra computadora")
struct AbsentBranchTests {
    @Test("La detección automática no saca una rama cuyo worktree está en otra computadora; sí una de acá")
    func keepsAbsent() throws {
        var away = Branch(name: "pagos", mode: .worktree, worktreePath: "/repo-pagos")
        away.absent = true
        let gone = Branch(name: "viejo", mode: .worktree, worktreePath: "/repo-viejo")
        let project = Project(name: "repo", path: "/repo", branches: [Branch(name: "main", mode: .main), away, gone])
        let worktrees = [GitWorktree(path: "/repo", branch: "main")]
        let result = try #require(WorktreeSync.apply(worktrees, to: project, exists: { $0 == "/repo" }))
        #expect(result.project.branches.map(\.name) == ["main", "pagos"] && result.removed == [gone.id])
    }

    @Test("Cuando aparece su worktree (en la misma carpeta o en otra) deja de estar ausente")
    func arrives() throws {
        var away = Branch(name: "pagos", mode: .worktree, worktreePath: "/Users/beto/repo-pagos")
        away.absent = true
        let project = Project(name: "repo", path: "/repo", branches: [Branch(name: "main", mode: .main), away])
        let elsewhere = [GitWorktree(path: "/repo", branch: "main"),
                         GitWorktree(path: "/Volumes/x/repo-pagos", branch: "pagos")]
        let moved = try #require(WorktreeSync.apply(elsewhere, to: project, exists: { $0 != "/Users/beto/repo-pagos" }))
        #expect(moved.project.branches[1].absent == nil && moved.project.branches[1].worktreePath == "/Volumes/x/repo-pagos")
        #expect(moved.project.branches[1].id == away.id && moved.added.isEmpty)

        let same = [GitWorktree(path: "/repo", branch: "main"),
                    GitWorktree(path: "/Users/beto/repo-pagos", branch: "pagos")]
        let here = try #require(WorktreeSync.apply(same, to: project, exists: { _ in true }))
        #expect(here.project.branches[1].absent == nil && here.project.branches[1].id == away.id)
    }
}
