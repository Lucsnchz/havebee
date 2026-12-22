import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

@discardableResult
private func shell(_ command: String, in cwd: String) -> CommandResult {
    let r = ProcessCommandRunner().run("/bin/sh", ["-c", command], cwd: cwd, environment: [
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.com",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.com",
    ])
    if !r.ok { Issue.record("Falló: \(command)\n\(r.errorMessage)") }
    return r
}

private struct NotWaiting: Error {}

/// Dos computadoras (oficina y casa) en la misma cuenta del servidor falso, con un remoto de git.
@MainActor
private struct TwoComputers {
    let server = FakeAccountServer()
    let shared = TempDir("hive-sync")
    let remote: String
    let office = TestWorld()
    let house = TestWorld()
    let officeStore: AppStore
    let houseStore: AppStore
    let email: String
    /// El servidor de verdad (`HAVEBEE_API_URL`), si se pidió; si no, el falso.
    let live: URL?
    /// El kit que se mostró al crear la cuenta en la oficina.
    var recoveryCode = ""

    /// `live`: contra `havebee-api` en local (ver `StoreLiveServerTests`).
    init(live: Bool = false) async throws {
        self.live = live ? ProcessInfo.processInfo.environment["HAVEBEE_API_URL"].flatMap(URL.init(string:)) : nil
        email = live ? "prueba-\(UUID().uuidString.prefix(8).lowercased())@example.com" : "ana@example.com"
        remote = shared.subdir("tienda.git").path
        let seed = shared.subdir("seed").path
        shell("git init -q -b main && printf '# Tienda\\n' > README.md && git add -A && git commit -qm Inicio", in: seed)
        shell("git init -q --bare -b main \(shellQuote(remote)) && git -C \(shellQuote(seed)) push -q \(shellQuote(remote)) main", in: shared.path)
        if let url = self.live {
            office.useLiveAccount(url, name: "Mac de la oficina")
            house.useLiveAccount(url, name: "Mac de casa")
        } else {
            office.useAccount(server, name: "Mac de la oficina")
            house.useAccount(server, name: "Mac de casa")
        }
        officeStore = office.makeStore()
        houseStore = house.makeStore()
        // La oficina crea la cuenta; casa entra y la oficina la aprueba.
        try await signIn(officeStore)
        recoveryCode = try #require(officeStore.account.kit?.code)
        try await signIn(houseStore)
        guard case .awaitingApproval(let code, _) = houseStore.account.phase else { throw NotWaiting() }
        await officeStore.account.refresh()
        let invite = try #require(officeStore.account.invites.first)
        #expect(await officeStore.account.approve(invite, code: code))
        await houseStore.account.checkApproval()
        #expect(houseStore.account.phase == .ready)
        await officeStore.account.refresh()
        await houseStore.account.refresh()
        #expect(officeStore.accountSync != nil && houseStore.accountSync != nil)
    }

    func signIn(_ store: AppStore) async throws {
        await store.account.load()
        await store.account.sendCode(to: email)
        await store.account.verify(code: try #require(live == nil ? server.code(for: email) : mailedCode()))
    }

    /// El último código que el servidor de verdad «mandó» a este mail: lo escribe en su registro.
    func mailedCode() throws -> String? {
        let log = ProcessInfo.processInfo.environment["HAVEBEE_API_LOG"] ?? ""
        let text = try String(contentsOfFile: log, encoding: .utf8)
        // El código va en el cuerpo, no en el asunto. Los encabezados terminan en «\r\n».
        let pattern = try Regex("To: \(NSRegularExpression.escapedPattern(for: email))\\s+Subject: [\\s\\S]*?Tu código para entrar a Havebee es:\\s+([0-9]{6})")
        return text.matches(of: pattern).last.map { String($0.output[1].substring!) }
    }

    var officeDevice: String { officeStore.account.syncContext?.device ?? "" }
    var houseDevice: String { houseStore.account.syncContext?.device ?? "" }

    /// Un clon del remoto en `~/Herd/tienda` de esa computadora.
    func clone(in world: TestWorld) -> String {
        let repo = world.home.appendingPathComponent("Herd/tienda").path
        try? FileManager.default.createDirectory(atPath: (repo as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        shell("git clone -q \(shellQuote(remote)) \(shellQuote(repo))", in: shared.path)
        return repo
    }

    /// La oficina con «tienda» y una sesión de Claude.
    func officeProject() async throws -> (project: Project, session: Session) {
        await officeStore.addProject(at: clone(in: office))
        let project = try #require(officeStore.repoProjects.first)
        officeStore.requestNewSession(branchId: try #require(project.branches.first).id, kind: .claude)
        let updated = try #require(officeStore.project(project.id))
        return (updated, try #require(updated.allSessions.last))
    }

    /// Una tercera computadora de la cuenta, aprobada por la oficina.
    func third(name: String = "MacBook") async throws -> (world: TestWorld, store: AppStore) {
        let world = TestWorld()
        if let live { world.useLiveAccount(live, name: name) } else { world.useAccount(server, name: name) }
        let store = world.makeStore()
        try await signIn(store)
        guard case .awaitingApproval(let code, _) = store.account.phase else { throw NotWaiting() }
        await officeStore.account.refresh()
        let invite = try #require(officeStore.account.invites.first)
        #expect(await officeStore.account.approve(invite, code: code))
        await store.account.checkApproval()
        await store.account.refresh()
        await officeStore.account.refresh()
        await houseStore.account.refresh()
        return (world, store)
    }

    /// La oficina con la sesión abierta y Claude trabajando, su conversación y un cambio sin commitear; casa
    /// ya clonó el proyecto y la ve «En “Mac de la oficina”».
    func working() async throws -> (project: Project, session: Session, agentId: String) {
        let (project, session) = try await officeProject()
        officeStore.activate(session.id)
        let agentId = try #require(officeStore.sessionContext(session.id)?.session.agentSessionId)
        let transcript = office.agents.claudeConfigDir.appendingPathComponent("projects")
            .appendingPathComponent(Handoff.claudeProjectFolder(project.path)).appendingPathComponent("\(agentId).jsonl")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"type":"user","cwd":"\#(project.path)"}"#.appending("\n").write(to: transcript, atomically: true, encoding: .utf8)
        officeStore.userInput(session.id, [13][...])
        officeStore.handle([HiveEvent(sessionId: session.id, source: "claude", name: "UserPromptSubmit",
                                      payload: ["prompt": "Hacé el checkout"], launchId: officeStore.runtimes[session.id]!.launchId)])
        try "pago\n".write(toFile: project.path + "/pago.txt", atomically: true, encoding: .utf8)
        await sync()
        await houseStore.cloneAwayProject(project.id)
        await sync()
        return (project, session, agentId)
    }

    var houseRepo: String { house.home.appendingPathComponent("Herd/tienda").path }

    /// Una vuelta: la oficina sube, casa baja y sube, la oficina baja.
    func sync() async {
        await officeStore.syncNow()
        await houseStore.syncNow()
        await officeStore.syncNow()
    }
}

@MainActor
@Suite("Store: proyectos y sesiones en todas las computadoras de la cuenta")
struct StoreSyncTests {
    @Test("Lo de la oficina aparece en casa como «No está en esta computadora»; al clonarlo trae sus sesiones, que acá no se abren")
    func clonesAway() async throws {
        let c = try await TwoComputers()
        let (project, session) = try await c.officeProject()
        await c.sync()

        let away = try #require(c.houseStore.awayProjects.first)
        #expect(c.houseStore.awayProjects.count == 1 && away.id == project.id && away.name == "tienda" && away.sessions == 1)
        #expect(away.folder == c.house.home.appendingPathComponent("Herd/tienda").path && away.remote == c.remote)
        #expect(c.houseStore.repoProjects.isEmpty)

        await c.houseStore.cloneAwayProject(away.id)
        let here = try #require(c.houseStore.project(project.id))
        #expect(here.path == away.folder && c.houseStore.awayProjects.isEmpty)
        #expect(FileManager.default.fileExists(atPath: away.folder + "/README.md"))
        let copy = try #require(here.allSessions.first { $0.id == session.id })
        #expect(copy.elsewhere == c.officeDevice && copy.name == session.name)
        #expect(c.houseStore.account.deviceName(for: c.officeDevice) == "Mac de la oficina")
        let launches = c.house.processes.launches.count
        c.houseStore.activate(session.id)
        #expect(c.house.processes.launches.count == launches)

        // En la oficina sigue siendo suya, y una sesión nueva de casa vive en casa.
        c.houseStore.requestNewSession(branchId: try #require(here.branches.first).id, kind: .shell)
        let mine = try #require(c.houseStore.project(project.id)?.allSessions.last)
        await c.sync()
        let there = try #require(c.officeStore.project(project.id))
        #expect(there.allSessions.first { $0.id == session.id }?.elsewhere == nil)
        #expect(there.allSessions.first { $0.id == mine.id }?.elsewhere == c.houseDevice)
        #expect(c.houseStore.project(project.id)?.allSessions.first { $0.id == mine.id }?.elsewhere == nil)
    }

    @Test("Cambios a la vez: el nombre en la oficina y el color en casa quedan los dos, en las dos")
    func concurrentEdits() async throws {
        let c = try await TwoComputers()
        let (project, _) = try await c.officeProject()
        await c.sync()
        await c.houseStore.cloneAwayProject(project.id)
        await c.sync()

        c.officeStore.projects.updateProject(project.id) { $0.name = "Tienda online" }
        c.officeStore.saveNow()
        c.houseStore.projects.updateProject(project.id) { $0.color = .purple }
        c.houseStore.saveNow()
        await c.sync()
        for store in [c.officeStore, c.houseStore] {
            let synced = try #require(store.project(project.id))
            #expect(synced.name == "Tienda online" && synced.color == .purple)
        }
    }

    /// Las pestañas de un proyecto, en el orden en que se ven.
    private func tabs(_ store: AppStore, _ projectId: UUID) -> [UUID] {
        store.project(projectId).map { ProjectTabs.make($0).tabs.map(\.id) } ?? []
    }

    /// «tienda» en las dos, con tres sesiones de la oficina.
    private func threeTabs(_ c: TwoComputers) async throws -> (projectId: UUID, tabs: [UUID]) {
        let (project, _) = try await c.officeProject()
        for _ in 1...2 { c.officeStore.requestNewSession(branchId: try #require(project.branches.first).id, kind: .shell) }
        await c.sync()
        await c.houseStore.cloneAwayProject(project.id)
        await c.sync()
        return (project.id, tabs(c.officeStore, project.id))
    }

    @Test("Ordenar las pestañas en una las ordena en la otra, sin pelearse; volver al orden por rama también")
    func tabOrder() async throws {
        let c = try await TwoComputers()
        let (id, t) = try await threeTabs(c)
        #expect(t.count == 3 && tabs(c.houseStore, id) == t)

        c.officeStore.moveTab(t[2], to: 0)
        await c.sync()
        #expect(tabs(c.officeStore, id) == [t[2], t[0], t[1]] && tabs(c.houseStore, id) == [t[2], t[0], t[1]])
        // Casa mueve otra y la oficina, a la vez, le cambia el nombre a una: quedan las dos cosas.
        c.houseStore.moveTab(t[0], to: 2)
        c.officeStore.projects.updateSession(t[1]) { $0.name = "Servidor" }
        await c.sync()
        for store in [c.officeStore, c.houseStore] {
            #expect(tabs(store, id) == [t[2], t[1], t[0]] && store.sessionContext(t[1])?.session.name == "Servidor")
        }
        // Ordenar en las dos a la vez: gana una y las dos quedan iguales, y así siguen.
        c.officeStore.moveTab(t[2], to: 1)
        c.houseStore.moveTab(t[2], to: 2)
        await c.sync()
        await c.sync()
        let agreed = tabs(c.officeStore, id)
        #expect(tabs(c.houseStore, id) == agreed)
        await c.sync()
        #expect(tabs(c.officeStore, id) == agreed && tabs(c.houseStore, id) == agreed)

        c.houseStore.resetTabOrder(id)
        await c.sync()
        #expect(try !ProjectTabs.hasManualOrder(#require(c.officeStore.project(id))) && tabs(c.officeStore, id) == tabs(c.houseStore, id))
    }

    @Test("Volver al orden por rama en la oficina mientras casa, sin red, abre una sesión: las dos quedan por rama")
    func resetWhileAdding() async throws {
        let c = try await TwoComputers()
        let (id, t) = try await threeTabs(c)
        c.officeStore.moveTab(t[2], to: 0)
        await c.sync()

        c.officeStore.resetTabOrder(id)
        c.houseStore.requestNewSession(branchId: try #require(c.houseStore.project(id)?.branches.first).id, kind: .shell)
        let new = try #require(tabs(c.houseStore, id).last)
        await c.sync()
        await c.sync()
        for store in [c.officeStore, c.houseStore] {
            #expect(try tabs(store, id) == [t[2], t[0], t[1], new] && !ProjectTabs.hasManualOrder(#require(store.project(id))))
        }
        // Deshacerlo también llega.
        c.officeStore.performUndo()
        await c.sync()
        #expect(try ProjectTabs.hasManualOrder(#require(c.houseStore.project(id))) && tabs(c.houseStore, id) == tabs(c.officeStore, id))
    }

    @Test("Al actualizar una computadora que no conocía el orden, toma el de las otras en vez de borrarlo")
    func tabOrderAfterUpdate() async throws {
        let c = try await TwoComputers()
        let (id, t) = try await threeTabs(c)
        c.officeStore.moveTab(t[2], to: 0)
        await c.sync()
        // La versión anterior: guardó el campo en su documento, pero nunca lo aplicó ni dejó la marca.
        c.houseStore.projects.updateProject(id) { project in
            for index in project.branches[0].sessions.indices { project.branches[0].sessions[index].tabOrder = nil }
        }
        c.houseStore.accountSync?.state.tabsRead = nil
        await c.houseStore.syncNow()
        await c.officeStore.syncNow()
        #expect(tabs(c.houseStore, id) == [t[2], t[0], t[1]] && tabs(c.officeStore, id) == [t[2], t[0], t[1]])
    }

    @Test("Lo que se quita en una se quita en la otra, y no vuelve")
    func removals() async throws {
        let c = try await TwoComputers()
        let (project, session) = try await c.officeProject()
        c.officeStore.requestNewSession(branchId: try #require(project.branches.first).id, kind: .shell)
        let other = try #require(c.officeStore.project(project.id)?.allSessions.last)
        await c.sync()
        await c.houseStore.cloneAwayProject(project.id)
        await c.sync()
        #expect(c.houseStore.project(project.id)?.allSessions.count == 2)

        // Casa quita la terminal de la oficina: se va de las dos (y en la oficina se corta).
        #expect(await c.houseStore.performRemove(.session(other.id)))
        await c.sync()
        await c.sync()
        for store in [c.officeStore, c.houseStore] {
            #expect(store.project(project.id)?.allSessions.map(\.id) == [session.id])
        }
        #expect(c.officeStore.runtimes[other.id] == nil)

        // La oficina quita el proyecto: se va de casa, sin volver a «No está en esta computadora».
        #expect(await c.officeStore.performRemove(.project(project.id)))
        await c.sync()
        await c.sync()
        #expect(c.houseStore.project(project.id) == nil && c.houseStore.awayProjects.isEmpty)
        #expect(c.officeStore.awayProjects.isEmpty)
    }

    @Test("Las dos ya tenían el repo: queda un solo proyecto, con las sesiones de las dos", arguments: [true, false])
    func mergesInstalls(officeKeeps: Bool) async throws {
        let c = try await TwoComputers()
        await c.officeStore.addProject(at: c.clone(in: c.office))
        await c.houseStore.addProject(at: c.clone(in: c.house))
        // Los ids deciden cuál queda: se prueban los dos casos.
        let low = UUID(uuidString: "10000000-0000-0000-0000-000000000000")!
        let high = UUID(uuidString: "f0000000-0000-0000-0000-000000000000")!
        let officeId = officeKeeps ? low : high, houseId = officeKeeps ? high : low
        for (store, id) in [(c.officeStore, officeId), (c.houseStore, houseId)] {
            let local = try #require(store.repoProjects.first)
            var renamed = local
            renamed.id = id
            store.rekeyProject(from: local, to: renamed)
            store.requestNewSession(branchId: try #require(renamed.branches.first).id, kind: .claude)
        }
        let officeSession = try #require(c.officeStore.project(officeId)?.allSessions.last)
        let houseSession = try #require(c.houseStore.project(houseId)?.allSessions.last)

        await c.sync()
        await c.sync()
        let kept = officeKeeps ? officeId : houseId
        for store in [c.officeStore, c.houseStore] {
            #expect(store.repoProjects.map(\.id) == [kept])
            #expect(store.awayProjects.isEmpty)
            let project = try #require(store.project(kept))
            #expect(project.branches.count == 1 && project.branches[0].name == "main")
            #expect(Set(project.branches[0].sessions.map(\.id)) == [officeSession.id, houseSession.id])
        }
        let office = try #require(c.officeStore.project(kept))
        #expect(office.allSessions.first { $0.id == houseSession.id }?.elsewhere == c.houseDevice)
        #expect(office.allSessions.first { $0.id == officeSession.id }?.elsewhere == nil)
        #expect(office.path == c.office.home.appendingPathComponent("Herd/tienda").path)
        #expect(c.houseStore.project(kept)?.path == c.house.home.appendingPathComponent("Herd/tienda").path)
        // La sesión de casa sigue abriéndose en casa.
        #expect(c.houseStore.runtimes[houseSession.id] != nil && c.houseStore.runtimes[officeSession.id] != nil)
    }

    @Test("Un worktree de la oficina no se borra en casa: queda como rama ausente y la revisión de git no la saca")
    func absentWorktree() async throws {
        let c = try await TwoComputers()
        let (project, _) = try await c.officeProject()
        shell("git worktree add -q ../tienda-pagos -b pagos", in: project.path)
        await c.officeStore.refreshGitNow()
        let branch = try #require(c.officeStore.project(project.id)?.branches.first { $0.name == "pagos" })
        c.officeStore.requestNewSession(branchId: branch.id, kind: .claude)
        await c.sync()
        await c.houseStore.cloneAwayProject(project.id)
        await c.houseStore.refreshGitNow()
        await c.sync()

        let here = try #require(c.houseStore.project(project.id)?.branches.first { $0.id == branch.id })
        #expect(here.absent == true && here.worktreePath == c.house.home.appendingPathComponent("Herd/tienda-pagos").path)
        #expect(here.sessions.count == 1 && !c.houseStore.isMissing(here))
        #expect(c.officeStore.project(project.id)?.branches.contains { $0.id == branch.id } == true)
    }

    @Test("«Ocultar en esta computadora» lo saca de acá, pero sigue en la otra")
    func hides() async throws {
        let c = try await TwoComputers()
        let (project, _) = try await c.officeProject()
        await c.sync()
        c.houseStore.hideAwayProject(project.id)
        await c.sync()
        #expect(c.houseStore.awayProjects.isEmpty && c.officeStore.project(project.id) != nil)
    }

    @Test("Antes de aplicar cambios de otra computadora queda una copia del estado")
    func backsUp() async throws {
        let c = try await TwoComputers()
        let (project, _) = try await c.officeProject()
        await c.sync()
        await c.houseStore.cloneAwayProject(project.id)
        c.officeStore.projects.updateProject(project.id) { $0.name = "Tienda online" }
        c.officeStore.saveNow()
        c.house.advance(7200)
        await c.sync()
        let copies = try FileManager.default.contentsOfDirectory(atPath: c.house.paths.backupsDir.path)
        #expect(copies.contains { $0.hasPrefix("state-") && $0.hasSuffix(".json") })
        #expect(c.houseStore.project(project.id)?.name == "Tienda online")
    }

    @Test("Los ajustes que viajan llegan a la otra; los de fábrica de la nueva no pisan los tuyos; el editor no viaja")
    func settings() async throws {
        let c = try await TwoComputers()
        c.office.defaults.set(16, forKey: TerminalPreferences.fontSizeKey)
        c.office.defaults.set("dark", forKey: AppAppearance.key)
        c.office.defaults.set(false, forKey: AppSettings.notificationSoundKey)
        c.office.defaults.set("Cursor", forKey: ExternalApps.preferredEditorKey)
        // Casa tenía su apariencia y su tema: la primera vez gana lo de la cuenta, y lo que la cuenta no tiene se suma.
        c.house.defaults.set("light", forKey: AppAppearance.key)
        c.house.defaults.set("solarized", forKey: TerminalPreferences.themeKey)
        await c.sync()
        #expect(c.house.defaults.integer(forKey: TerminalPreferences.fontSizeKey) == 16)
        #expect(c.house.defaults.string(forKey: AppAppearance.key) == "dark")
        #expect(c.house.defaults.object(forKey: AppSettings.notificationSoundKey) as? Bool == false)
        #expect(c.house.defaults.string(forKey: ExternalApps.preferredEditorKey) == nil)
        #expect(c.office.defaults.string(forKey: TerminalPreferences.themeKey) == "solarized")

        // Después, el último cambio gana, en cualquiera de las dos.
        c.house.defaults.set("bar", forKey: TerminalPreferences.cursorKey)
        c.house.defaults.set(true, forKey: AppSettings.notificationSoundKey)
        await c.sync()
        #expect(c.office.defaults.string(forKey: TerminalPreferences.cursorKey) == "bar")
        #expect(c.office.defaults.object(forKey: AppSettings.notificationSoundKey) as? Bool == true)
        #expect(c.house.defaults.integer(forKey: TerminalPreferences.fontSizeKey) == 16)
    }

    @Test("Al actualizar una computadora que no conocía un ajuste, toma el que ya había llegado; si acá elegiste otro, queda el tuyo",
          arguments: [nil, true])
    func settingsAfterUpdate(chosenHere: Bool?) async throws {
        let c = try await TwoComputers()
        c.office.defaults.set(false, forKey: AppSettings.longCommandsKey)
        await c.sync()
        // La versión anterior guardó el campo en su documento, pero no lo aplicó ni dejó la marca.
        c.house.defaults.removeObject(forKey: AppSettings.longCommandsKey)
        c.houseStore.accountSync?.state.settingsRead = nil
        if let chosenHere { c.house.defaults.set(chosenHere, forKey: AppSettings.longCommandsKey) }
        await c.sync()
        for world in [c.office, c.house] {
            #expect(world.defaults.object(forKey: AppSettings.longCommandsKey) as? Bool == chosenHere ?? false)
        }
        // Una sola vez: después vale lo que haya acá.
        #expect(c.houseStore.accountSync?.state.settingsRead == Set(AppStore.syncedSettings))
    }

    // MARK: - Capturas

    func check(_ view: some View, size: CGSize, name: String) async {
        let defaults = UserDefaults(suiteName: "sync-\(UUID().uuidString)")!
        let reps = await Snapshot.render(view, size: size, name: name, defaults: defaults, settle: 0.6)
        #expect(reps.count == 2, "No se pudo dibujar \(name)")
        for rep in reps { #expect(Snapshot.distinctColors(rep) > 3, "\(name) parece vacía") }
    }

    @Test("«No está en esta computadora», sus acciones y la sesión que vive en otra, en claro y en oscuro")
    func screens() async throws {
        let c = try await TwoComputers()
        let (project, session) = try await c.officeProject()
        c.officeStore.projects.updateSession(session.id) { $0.lastMessage = "Listo: el checkout ya cobra con Mercado Pago." }
        c.officeStore.history.ensureMarkdown(session: session, place: "tienda › main")
        c.officeStore.history.append(HistoryEntry(date: Snapshot.now.addingTimeInterval(-600), role: .user,
                                                  text: "Sumá Mercado Pago al checkout", agent: .claude),
                                     sessionId: session.id, agentName: "Claude")
        c.officeStore.history.append(HistoryEntry(date: Snapshot.now.addingTimeInterval(-300), role: .assistant,
                                                  text: "Listo: el checkout ya cobra con Mercado Pago.", agent: .claude),
                                     sessionId: session.id, agentName: "Claude")
        c.officeStore.saveNow()
        await c.sync()
        let away = try #require(c.houseStore.awayProjects.first)
        await check(List { AwayProjectsSection() }.listStyle(.sidebar).environment(c.houseStore),
                    size: CGSize(width: 260, height: 120), name: "sync-1-otras-computadoras")
        await check(AwayProjectActions(project: away) {}.environment(c.houseStore),
                    size: CGSize(width: 300, height: 230), name: "sync-2-acciones")

        await c.houseStore.cloneAwayProject(away.id)
        await c.sync()
        let here = try #require(c.houseStore.project(project.id))
        let copy = try #require(here.allSessions.first { $0.id == session.id })
        await check(SessionRow(project: here, branch: here.branches[0], session: copy).padding(8).environment(c.houseStore),
                    size: CGSize(width: 260, height: 40), name: "sync-3-fila")
        await check(ElsewherePlaceholder(session: copy, home: try #require(copy.elsewhere)).environment(c.houseStore),
                    size: CGSize(width: 560, height: 460), name: "sync-4-en-otra")
        // «Seguir acá» sin respuesta: aparece «Seguir igual».
        c.houseStore.following[session.id] = .asking(since: c.house.now.addingTimeInterval(-40))
        await check(ElsewherePlaceholder(session: copy, home: try #require(copy.elsewhere)).environment(c.houseStore),
                    size: CGSize(width: 560, height: 300), name: "sync-5-sin-respuesta")
        c.houseStore.following[session.id] = .failed("La está pidiendo «MacBook». Probá de nuevo en un rato.")
        await check(ElsewherePlaceholder(session: copy, home: try #require(copy.elsewhere)).environment(c.houseStore),
                    size: CGSize(width: 560, height: 260), name: "sync-6-no-se-pudo")
    }
}

@MainActor
@Suite("Store: historial y conversaciones en la cuenta")
struct StoreSessionFilesTests {
    /// La conversación de Claude de una sesión de la oficina, en su carpeta de Claude.
    @discardableResult
    fileprivate func transcript(_ c: TwoComputers, _ session: Session, _ project: Project, conversation: String, size: Int = 0,
                    working: Bool = false) throws -> URL {
        c.officeStore.projects.updateSession(session.id) {
            $0.agentSessionId = conversation
            $0.lastActivityAt = c.office.now
        }
        let url = c.office.agents.claudeConfigDir.appendingPathComponent("projects")
            .appendingPathComponent(Handoff.claudeProjectFolder(project.path)).appendingPathComponent("\(conversation).jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(#"{"type":"user","cwd":"\#(project.path)"}"#.utf8) + Data("\n".utf8)
        // Bytes al azar: no se comprimen, así ocupan lo que dicen.
        if size > 0 { data += Data((0..<size).map { _ in UInt8.random(in: 0...255) }) }
        try data.write(to: url)
        return url
    }

    func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double.random(in: 1...1000))],
                                              ofItemAtPath: url.path)
    }

    fileprivate func known(_ store: AppStore, _ kind: SyncKind) async -> [SyncLedger.Entry] {
        guard let sync = store.accountSync else { return [] }
        return await sync.objects.known(kind)
    }

    @Test("El historial de una sesión de la oficina llega a casa, se ve y sigue llegando lo nuevo")
    func historyArrives() async throws { try await historyArrivesFlow(TwoComputers()) }

    fileprivate func historyArrivesFlow(_ c: TwoComputers) async throws {
        let (project, session) = try await c.officeProject()
        c.officeStore.history.ensureMarkdown(session: session, place: "tienda › main")
        c.officeStore.history.append(HistoryEntry(date: c.office.now, role: .user, text: "Hacé el checkout", agent: .claude),
                                     sessionId: session.id, agentName: "Claude")
        await c.sync()
        await c.houseStore.cloneAwayProject(project.id)
        await c.sync()
        #expect(c.houseStore.history.load(session.id).map(\.text) == ["Hacé el checkout"])
        #expect((c.houseStore.historyVersions[session.id] ?? 0) > 0)

        c.officeStore.history.append(HistoryEntry(date: c.office.now, role: .assistant, text: "Listo", agent: .claude),
                                     sessionId: session.id, agentName: "Claude")
        await c.sync()
        #expect(c.houseStore.history.load(session.id).map(\.text) == ["Hacé el checkout", "Listo"])
        let markdown = try String(contentsOf: c.houseStore.history.markdownURL(session.id), encoding: .utf8)
        #expect(markdown.contains("Listo"))
    }

    @Test("La conversación sube; sin usar hace 14 días se saca de la cuenta y queda en la computadora; al usarla vuelve")
    func conversationAge() async throws {
        let c = try await TwoComputers()
        let (project, session) = try await c.officeProject()
        let url = try transcript(c, session, project, conversation: "conv-1")
        await c.officeStore.syncNow()
        #expect(await known(c.officeStore, .conversation).map(\.ref) == ["claude/conv-1.jsonl"])

        c.office.advance(15 * 86_400)
        await c.officeStore.syncNow()
        #expect(await known(c.officeStore, .conversation).isEmpty)
        #expect(FileManager.default.fileExists(atPath: url.path))

        c.officeStore.projects.updateSession(session.id) { $0.lastActivityAt = c.office.now }
        await c.officeStore.syncNow()
        #expect(await known(c.officeStore, .conversation).map(\.ref) == ["claude/conv-1.jsonl"])
    }

    @Test("Mientras el agente trabaja, la conversación no sube a cada rato: sube al terminar el turno")
    func waitsForTurn() async throws {
        let c = try await TwoComputers()
        let (project, session) = try await c.officeProject()
        let url = try transcript(c, session, project, conversation: "conv-1")
        await c.officeStore.syncNow()
        let sync = try #require(c.officeStore.accountSync)
        let first = try #require(await sync.files.entry(.conversation, "claude/conv-1.jsonl")).size

        try append("{\"type\":\"assistant\"}\n", to: url)
        c.officeStore.runtimes[session.id]?.status = .working
        await c.officeStore.syncNow()
        #expect(await sync.files.entry(.conversation, "claude/conv-1.jsonl")?.size == first)
        #expect(await known(c.officeStore, .conversation).count == 1)

        c.officeStore.runtimes[session.id]?.status = .waiting
        await c.officeStore.syncNow()
        #expect(try #require(await sync.files.entry(.conversation, "claude/conv-1.jsonl")).size > first)
    }

    @Test("Quitar una sesión saca de la cuenta su historial y su conversación")
    func removalCleansUp() async throws {
        let c = try await TwoComputers()
        let (project, session) = try await c.officeProject()
        try transcript(c, session, project, conversation: "conv-1")
        c.officeStore.history.append(HistoryEntry(date: c.office.now, role: .user, text: "Hola", agent: .claude),
                                     sessionId: session.id, agentName: "Claude")
        await c.sync()
        #expect(await !known(c.officeStore, .history).isEmpty)
        await c.houseStore.cloneAwayProject(project.id)
        await c.sync()
        #expect(await c.houseStore.performRemove(.session(session.id)))
        await c.sync()
        await c.sync()
        let history = await known(c.officeStore, .history)
        let conversations = await known(c.officeStore, .conversation)
        #expect(history.isEmpty && conversations.isEmpty)
        #expect(c.officeStore.project(project.id)?.allSessions.isEmpty == true)
    }

    @Test("Con la cuenta llena se sacan primero las conversaciones más viejas de acá; el historial sigue")
    func quota() async throws {
        let c = try await TwoComputers()
        let (project, old) = try await c.officeProject()
        try transcript(c, old, project, conversation: "vieja", size: 300_000)
        c.office.advance(3 * 86_400)
        let branch = try #require(project.branches.first)
        c.officeStore.requestNewSession(branchId: branch.id, kind: .claude)
        let new = try #require(c.officeStore.project(project.id)?.allSessions.last)
        await c.officeStore.syncNow()
        #expect(await known(c.officeStore, .conversation).map(\.ref) == ["claude/vieja.jsonl"])

        c.server.quotaBytes = c.server.usage(email: c.email) + 100_000
        try transcript(c, new, project, conversation: "nueva", size: 300_000)
        c.officeStore.history.append(HistoryEntry(date: c.office.now, role: .user, text: "Sigo", agent: .claude),
                                     sessionId: new.id, agentName: "Claude")
        await c.officeStore.syncNow()
        #expect(await known(c.officeStore, .conversation).map(\.ref) == ["claude/nueva.jsonl"])
        #expect(await known(c.officeStore, .history).contains { $0.ref.hasPrefix(new.id.uuidString.lowercased()) })
    }
}

@MainActor
@Suite("Store: seguir una sesión en otra computadora de la cuenta")
struct StoreFollowTests {
    func transcript(_ world: TestWorld, _ repo: String, _ agentId: String) -> URL {
        world.agents.claudeConfigDir.appendingPathComponent("projects")
            .appendingPathComponent(Handoff.claudeProjectFolder(repo)).appendingPathComponent("\(agentId).jsonl")
    }

    func transfers(_ store: AppStore) async -> [SyncLedger.Entry] {
        guard let sync = store.accountSync else { return [] }
        return await sync.objects.known(.transfer)
    }

    @Test("«Seguir acá»: la oficina la corta y la manda; casa la instala y Claude retoma solo")
    func followHere() async throws { try await followHereFlow(TwoComputers()) }

    fileprivate func followHereFlow(_ c: TwoComputers) async throws {
        let w = try await c.working()
        let id = w.session.id
        #expect(c.houseStore.sessionContext(id)?.session.elsewhere == c.officeDevice)
        c.houseStore.followHere(id)
        #expect(c.houseStore.following[id] == .asking(since: c.house.now))
        await c.houseStore.syncNow()
        await c.officeStore.syncNow()
        #expect(c.officeStore.sessionContext(id)?.session.elsewhere == c.houseDevice)
        #expect(c.officeStore.runtimes[id]?.status == .dormant)
        #expect(await transfers(c.officeStore).count == 1)

        await c.houseStore.syncNow()
        let ctx = try #require(c.houseStore.sessionContext(id))
        #expect(ctx.session.elsewhere == nil)
        #expect(c.houseStore.following[id] == nil)
        #expect(ctx.project.path == c.houseRepo)
        #expect(try String(contentsOfFile: c.houseRepo + "/pago.txt", encoding: .utf8) == "pago\n")
        #expect(try String(contentsOf: transcript(c.house, c.houseRepo, w.agentId), encoding: .utf8).contains(c.houseRepo))
        #expect(await transfers(c.houseStore).isEmpty)
        c.houseStore.activate(id)
        let launch = try #require(c.house.processes.launches.last)
        #expect(launch.directory == c.houseRepo)
        #expect(Array(launch.args.prefix(2)) == ["--resume", w.agentId])
        // Sigue sola, pero no con los permisos que tenía la conversación en la oficina.
        #expect(launch.args.last == InterruptedWork.prompt && launch.args.contains("manual"))

        // La oficina la ve en casa y no la abre.
        await c.sync()
        #expect(c.officeStore.sessionContext(id)?.session.elsewhere == c.houseDevice)
        let launches = c.office.processes.launches.count
        c.officeStore.activate(id)
        #expect(c.office.processes.launches.count == launches)
    }

    @Test("«Seguir acá» y el paquete se perdió: avisa en vez de traer una copia vieja; con «Seguir igual» sigue con lo guardado")
    func lostPackage() async throws {
        let c = try await TwoComputers()
        let w = try await c.working()
        let id = w.session.id
        c.houseStore.followHere(id)
        await c.houseStore.syncNow()
        await c.officeStore.syncNow()
        let package = try #require(await transfers(c.officeStore).first)
        try await c.officeStore.accountSync?.objects.destroy(.transfer, package.ref)

        await c.houseStore.syncNow()
        #expect(c.houseStore.sessionContext(id)?.session.elsewhere != nil, "no se instaló")
        guard case .failed(let message)? = c.houseStore.following[id] else { Issue.record("no avisó"); return }
        #expect(message.contains("Seguir igual"))
        #expect(c.houseStore.followCanSkipPackage(id))

        c.houseStore.followAnyway(id)
        await c.houseStore.syncNow()
        #expect(c.houseStore.sessionContext(id)?.session.elsewhere == nil)
        #expect(c.houseStore.following[id] == nil && !c.houseStore.followCanSkipPackage(id))
    }

    @Test("Una sesión no se manda a una computadora que no está en la cuenta, ni por un pedido con fecha futura", arguments: [false, true])
    func strangerAsks(future: Bool) async throws {
        let c = try await TwoComputers()
        let w = try await c.working()
        let id = w.session.id
        let sync = try #require(c.houseStore.accountSync)
        let asked = c.house.now.addingTimeInterval(future ? 86_400 : 0)
        let lease = SessionLease(holder: c.officeDevice, request: future ? c.houseDevice : UUID().uuidString.lowercased(),
                                 requestedAt: Int64(asked.timeIntervalSince1970 * 1000))
        #expect(try await c.houseStore.writeLease(lease, AppStore.ref(id), sync))
        await c.officeStore.syncNow()
        #expect(c.officeStore.accountSync?.state.leases?[AppStore.ref(id)] == lease, "la oficina lo leyó")
        #expect(c.officeStore.sessionContext(id)?.session.elsewhere == nil)
        #expect(c.officeStore.runtimes[id]?.status == .working)
        #expect(await transfers(c.officeStore).isEmpty)
    }

    @Test("Un ajuste con una forma rara no cierra la app ni se guarda, y algo cambiado en la cuenta se ve en Ajustes")
    func oddSettings() async throws {
        let c = try await TwoComputers()
        let sync = try #require(c.houseStore.accountSync)
        let keys = AppStore.syncedSettings
        #expect(keys.count > 4)
        var clock = SyncClock(device: "otra")
        var document = SyncDocument()
        let odd: [JSONValue] = [.array([.null]), .object(["a": .null]), .string(String(repeating: "x", count: 5000)), .array([])]
        document.set(Dictionary(uniqueKeysWithValues: zip(keys, odd)).merging([keys[4]: "bien"]) { $1 }, clock: &clock, now: c.house.now)
        c.houseStore.mergeSettings(document, sync, now: c.house.now)
        for key in keys.prefix(4) { #expect(c.house.defaults.object(forKey: key) == nil, "\(key)") }
        #expect(c.house.defaults.string(forKey: keys[4]) == "bien")

        await c.sync()
        #expect(c.houseStore.account.rejectedItems == 0)
        let id = try #require(await c.officeStore.accountSync?.objects.id(.settings, AppStore.settingsRef))
        c.officeStore.environment.defaults.set("otro", forKey: keys[4])
        await c.officeStore.syncNow()
        c.server.tamper(id) { $0.head = Data("cualquier cosa".utf8) }
        await c.houseStore.syncNow()
        #expect(c.houseStore.account.rejectedItems == 1)
    }

    /// Con qué quedó en solo lectura el último lanzamiento de Claude: el modo plan y los ajustes sin herramientas de edición.
    func isReadOnly(_ world: TestWorld) -> Bool {
        let args = world.processes.launches.last?.args ?? []
        return args.indices.contains { args[$0...].starts(with: ["--permission-mode", "plan"]) } && args.contains { $0.contains("claude-settings-read-only") }
    }

    @Test("Una segunda opinión sigue en solo lectura en la otra computadora y al volver, con «Seguir acá» o «Seguir igual»", arguments: [false, true])
    func secondOpinionStaysReadOnly(anyway: Bool) async throws {
        let c = try await TwoComputers()
        let w = try await c.working()
        let id = w.session.id, original = UUID()
        let start = SessionStart(effort: "high", permissions: .readOnly, secondOpinionOf: original)
        c.officeStore.projects.updateSession(id) { $0.start = start }
        await c.sync()

        c.houseStore.followHere(id)
        await c.houseStore.syncNow()
        if anyway {
            c.houseStore.followAnyway(id)
        } else {
            await c.officeStore.syncNow()
        }
        await c.houseStore.syncNow()
        let there = try #require(c.houseStore.sessionContext(id)?.session)
        // El esfuerzo era de la oficina; de qué charla opina lo sabe por la cuenta.
        #expect(there.elsewhere == nil && there.start == SessionStart(permissions: .readOnly, secondOpinionOf: original).justArrived)
        c.houseStore.activate(id)
        #expect(c.house.processes.launches.last?.args.contains("--resume") == true && isReadOnly(c.house))

        await c.sync()
        c.officeStore.followHere(id)
        await c.officeStore.syncNow()
        await c.houseStore.syncNow()
        await c.officeStore.syncNow()
        let back = try #require(c.officeStore.sessionContext(id)?.session)
        #expect(back.elsewhere == nil && back.start == start.justArrived)
        c.officeStore.activate(id)
        #expect(isReadOnly(c.office) && c.office.processes.launches.last?.args.contains("high") == true)
    }

    @Test("«Seguir igual» no sabe con qué permisos estaba allá: arranca preguntando, salvo que acá fuera en solo lectura", arguments: [
        (AgentPermissions?.none, "manual"), (.edits, "manual"), (.readOnly, "plan"),
    ])
    func followAnywayAsks(here: AgentPermissions?, mode: String) async throws {
        let c = try await TwoComputers()
        let w = try await c.working()
        let id = w.session.id
        c.officeStore.projects.updateSession(id) { $0.start = SessionStart(permissions: .ask) }
        await c.sync()
        // Lo que eligió casa una vez que la tuvo.
        c.houseStore.projects.updateSession(id) { $0.start = here.map { SessionStart(effort: "low", permissions: $0) } }
        c.houseStore.followHere(id)
        await c.houseStore.syncNow()
        c.houseStore.followAnyway(id)
        await c.houseStore.syncNow()
        #expect(c.houseStore.sessionContext(id)?.session.elsewhere == nil)
        c.houseStore.activate(id)
        let args = try #require(c.house.processes.launches.last).args
        #expect(args.contains("--resume") && args.indices.contains { args[$0...].starts(with: ["--permission-mode", mode]) })
        #expect(args.contains("low") == (here != nil))
        // Queda elegido: sigue así hasta que lo cambies en el agente.
        let start = try #require(c.houseStore.sessionContext(id)?.session.start)
        #expect(start.permissions == (here == .readOnly ? .readOnly : .ask))
    }

    @Test("El pedido que no salió queda como borrador donde lo escribiste, no viaja y no se manda solo al volver", arguments: [false, true])
    func pendingPromptStays(anyway: Bool) async throws {
        let c = try await TwoComputers()
        let w = try await c.working()
        let id = w.session.id
        c.officeStore.projects.updateSession(id) {
            $0.pendingWork = nil
            $0.recoveredDraft = "Otro borrador"
            $0.start = SessionStart(prompt: "Borrá las tablas viejas", permissions: .auto)
        }
        // «Seguir acá» con la otra prendida, o «Seguir igual» con la otra apagada hasta después.
        func follow(on here: AppStore, _ world: TestWorld, from there: AppStore) async throws {
            here.followHere(id)
            await here.syncNow()
            if anyway { here.followAnyway(id) } else { await there.syncNow() }
            await here.syncNow()
            #expect(here.sessionContext(id)?.session.elsewhere == nil)
            here.activate(id)
            let args = try #require(world.processes.launches.last).args
            #expect(args.contains("--resume") && !args.contains { $0.contains("Borrá las tablas") })
            await there.syncNow()
            #expect(there.sessionContext(id)?.session.elsewhere != nil)
        }
        try await follow(on: c.houseStore, c.house, from: c.officeStore)
        let draft = "Otro borrador\n\nBorrá las tablas viejas"
        let away = try #require(c.officeStore.sessionContext(id)?.session)
        #expect(away.recoveredDraft == draft && away.start == SessionStart(permissions: .auto))
        // El borrador que ya había viaja cifrado en el paquete; con «Seguir igual» no hay paquete.
        #expect(c.houseStore.sessionContext(id)?.session.recoveredDraft == (anyway ? nil : "Otro borrador"))

        try await follow(on: c.officeStore, c.office, from: c.houseStore)
        #expect(c.officeStore.sessionContext(id)?.session.recoveredDraft == draft)
    }

    @Test("Si quitás en otra computadora la sesión o su proyecto, el borrador que quedó acá se guarda en una archivada, con un aviso", arguments: [false, true])
    func draftSurvivesRemoval(wholeProject: Bool) async throws {
        let c = try await TwoComputers()
        let w = try await c.working()
        let id = w.session.id, draft = "Borrá las tablas viejas"
        c.officeStore.projects.updateSession(id) { $0.start = SessionStart(prompt: draft) }
        c.houseStore.followHere(id)
        await c.houseStore.syncNow()
        await c.sync()
        #expect(c.officeStore.sessionContext(id)?.session.elsewhere == c.houseDevice)
        let name = try #require(c.officeStore.sessionContext(id)?.session.name)

        #expect(await c.houseStore.performRemove(wholeProject ? .project(w.project.id) : .session(id)))
        await c.sync()
        await c.sync()
        #expect(c.officeStore.sessionContext(id) == nil)
        let place = try #require(wholeProject ? c.officeStore.scratchProject : c.officeStore.project(w.project.id))
        let kept = try #require(place.allSessions.first { $0.recoveredDraft != nil })
        #expect(kept.isArchived && kept.name == name && kept.recoveredDraft == draft && kept.agentSessionId == nil)
        let post = try #require(c.office.notifier.posts.last)
        #expect(post.title == "Guardé un borrador que no se envió" && post.body.contains("«\(wholeProject ? place.name : "main")»"))
        c.officeStore.openFromNotification(post.sessionId)
        #expect(c.officeStore.selection == .branch(place.branches[0].id))

        // Restaurada, abre una conversación nueva con el borrador a la vista: no se manda solo.
        let launches = c.office.processes.launches.count
        c.officeStore.unarchive(kept.id)
        c.officeStore.activate(kept.id)
        #expect(c.office.processes.launches.count == launches + 1)
        #expect(c.office.processes.launches.last?.args.contains { $0.contains(draft) } == false)
        #expect(c.officeStore.sessionContext(kept.id)?.session.recoveredDraft == draft)
    }

    @Test("Al quitar en la otra la archivada que guardaba el borrador, se va: no aparece otra")
    func draftDoesNotComeBack() async throws {
        let c = try await TwoComputers()
        let w = try await c.working()
        c.officeStore.projects.updateSession(w.session.id) { $0.recoveredDraft = "Hola" }
        #expect(await c.houseStore.performRemove(.session(w.session.id)))
        await c.sync()
        await c.sync()
        let kept = try #require(c.officeStore.project(w.project.id)?.allSessions.first)
        #expect(kept.recoveredDraft == "Hola" && c.houseStore.sessionContext(kept.id)?.session.recoveredDraft == nil)
        #expect(await c.houseStore.performRemove(.session(kept.id)))
        await c.sync()
        await c.sync()
        #expect(c.officeStore.project(w.project.id)?.allSessions.isEmpty == true)
    }

    @Test("Al salir de la cuenta no queda ningún borrador de las sesiones de otras computadoras: pudo venir de ellas")
    func signOutDropsDrafts() async throws {
        let c = try await TwoComputers()
        let w = try await c.working()
        c.houseStore.projects.updateSession(w.session.id) { $0.recoveredDraft = "Hola" }
        await c.houseStore.account.signOut()
        #expect(c.houseStore.project(w.project.id)?.allSessions.isEmpty == true)
    }

    @Test("Una computadora que se actualiza después de que llegó una segunda opinión la abre en solo lectura desde la primera vez")
    func secondOpinionAfterUpdate() async throws {
        let c = try await TwoComputers()
        let w = try await c.working()
        let id = w.session.id
        let start = SessionStart(permissions: .readOnly, secondOpinionOf: UUID())
        c.officeStore.projects.updateSession(id) { $0.start = start }
        await c.sync()
        c.houseStore.followHere(id)
        await c.sync()
        await c.houseStore.syncNow()
        #expect(c.houseStore.sessionContext(id)?.session.elsewhere == nil)
        // La versión anterior guardó el campo en su documento, pero no lo aplicó. En un worktree no se espera a git
        // para abrirla.
        c.houseStore.projects.updateSession(id) { $0.start = nil }
        c.houseStore.projects.updateBranch(w.project.branches[0].id) {
            $0.mode = .worktree
            $0.worktreePath = c.houseRepo
        }
        c.houseStore.saveNow()

        // Actualizada, la abrís antes de que mire la cuenta.
        let updated = c.house.makeStore()
        #expect(updated.accountSync == nil && updated.sessionContext(id)?.session.start == start)
        updated.activate(id)
        let args = try #require(c.house.processes.launches.last).args
        #expect(args.contains("plan") && args.contains { $0.contains("-read-only") })
        // Y queda guardado.
        updated.saveNow()
        try FileManager.default.removeItem(at: c.house.paths.syncDir)
        #expect(c.house.makeStore().sessionContext(id)?.session.start == start)
    }

    @Test("Una sesión que nadie pidió no se instala aunque la cuenta diga que es de acá; si la pedís, sí")
    func unrequested() async throws {
        let c = try await TwoComputers()
        let w = try await c.working()
        let id = w.session.id
        // La oficina se la pasa a casa sin que casa la pida, como podría hacer una computadora que ya no es tuya.
        let office = try #require(c.officeStore.accountSync)
        let ctx = try #require(c.officeStore.sessionContext(id))
        try await c.officeStore.handOff(ctx, to: c.houseDevice, lease: SessionLease(holder: c.officeDevice), office)
        await c.houseStore.syncNow()
        #expect(c.houseStore.sessionContext(id)?.session.elsewhere == c.officeDevice)
        #expect(!FileManager.default.fileExists(atPath: c.houseRepo + "/pago.txt"))

        // Un paquete con un nombre que no es un UUID no se toca, ni se borra nada con él.
        let house = try #require(c.houseStore.accountSync)
        let incoming = c.house.paths.syncDir.appendingPathComponent("incoming")
        let victim = incoming.deletingLastPathComponent().appendingPathComponent("no-borrar")
        try FileManager.default.createDirectory(at: victim, withIntermediateDirectories: true)
        if case .success = await c.houseStore.installTransfer(id, "../no-borrar", house) { Issue.record("Instaló un paquete con un nombre raro") }
        #expect(FileManager.default.fileExists(atPath: victim.path))

        c.houseStore.followHere(id)
        await c.houseStore.syncNow()
        #expect(c.houseStore.sessionContext(id)?.session.elsewhere == nil)
        #expect(try String(contentsOfFile: c.houseRepo + "/pago.txt", encoding: .utf8) == "pago\n")
    }

    @Test("Si dos piden la misma sesión, gana una y la otra avisa")
    func twoAsk() async throws { try await twoAskFlow(TwoComputers()) }

    fileprivate func twoAskFlow(_ c: TwoComputers) async throws {
        let w = try await c.working()
        let id = w.session.id
        let laptop = try await c.third().store
        await laptop.syncNow()
        await laptop.cloneAwayProject(w.project.id)
        await laptop.syncNow()
        #expect(laptop.sessionContext(id)?.session.elsewhere == c.officeDevice)

        c.houseStore.followHere(id)
        laptop.followHere(id)
        await c.houseStore.syncNow()
        await laptop.syncNow()
        #expect(laptop.following[id] == .failed("La está pidiendo «Mac de casa». Probá de nuevo en un rato."))
        await c.officeStore.syncNow()
        await c.houseStore.syncNow()
        #expect(c.houseStore.sessionContext(id)?.session.elsewhere == nil)
        await laptop.syncNow()
        #expect(laptop.sessionContext(id)?.session.elsewhere == c.houseDevice)
    }

    @Test("«Seguir igual» con la oficina apagada: sigue con la conversación de la cuenta; al prenderse, la oficina guarda sus cambios en un stash")
    func followAnyway() async throws { try await followAnywayFlow(TwoComputers()) }

    fileprivate func followAnywayFlow(_ c: TwoComputers) async throws {
        let w = try await c.working()
        let id = w.session.id
        c.houseStore.followHere(id)
        await c.houseStore.syncNow()
        #expect(!c.houseStore.followIsQuiet(id))
        c.house.advance(31)
        #expect(c.houseStore.followIsQuiet(id))
        c.houseStore.followAnyway(id)
        await c.houseStore.syncNow()
        let ctx = try #require(c.houseStore.sessionContext(id))
        #expect(ctx.session.elsewhere == nil)
        #expect(c.houseStore.following[id] == nil)
        #expect(try String(contentsOf: transcript(c.house, c.houseRepo, w.agentId), encoding: .utf8).contains(c.houseRepo))
        // Lo que tenía sin commitear la oficina quedó allá.
        #expect(!FileManager.default.fileExists(atPath: c.houseRepo + "/pago.txt"))
        c.houseStore.activate(id)
        #expect(Array(try #require(c.house.processes.launches.last).args.prefix(2)) == ["--resume", w.agentId])

        // La oficina se prende: deja de abrirla y guarda sus cambios.
        await c.officeStore.syncNow()
        #expect(c.officeStore.sessionContext(id)?.session.elsewhere == c.houseDevice)
        #expect(c.officeStore.runtimes[id]?.status == .dormant)
        #expect(shell("git stash list", in: w.project.path).output.contains("Havebee"))
        #expect(!FileManager.default.fileExists(atPath: w.project.path + "/pago.txt"))
        let name = try #require(c.officeStore.sessionContext(id)?.session.name)
        #expect(c.office.notifier.posts.last?.title == "«\(name)» sigue en «Mac de casa»")
    }

    @Test("De vuelta a la oficina: su carpeta seguía como la dejó, así que se reemplaza sin stash")
    func roundTrip() async throws { try await roundTripFlow(TwoComputers()) }

    fileprivate func roundTripFlow(_ c: TwoComputers) async throws {
        let w = try await c.working()
        let id = w.session.id
        c.houseStore.followHere(id)
        await c.houseStore.syncNow()
        await c.officeStore.syncNow()
        await c.houseStore.syncNow()
        try "pago\nlisto\n".write(toFile: c.houseRepo + "/pago.txt", atomically: true, encoding: .utf8)

        c.officeStore.followHere(id)
        await c.officeStore.syncNow()
        await c.houseStore.syncNow()
        #expect(c.houseStore.sessionContext(id)?.session.elsewhere == c.officeDevice)
        await c.officeStore.syncNow()
        #expect(c.officeStore.sessionContext(id)?.session.elsewhere == nil)
        #expect(try String(contentsOfFile: w.project.path + "/pago.txt", encoding: .utf8) == "pago\nlisto\n")
        #expect(shell("git stash list", in: w.project.path).output.isEmpty)

        // Lo que pisó al volver se guardó aparte, y al salir de la cuenta se borra.
        let handoff = c.office.paths.root.appendingPathComponent("handoff")
        func entries(_ name: String) -> [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: handoff.appendingPathComponent(name).path)) ?? []
        }
        #expect(!entries("account-backups").isEmpty)
        #expect(entries("backups").isEmpty)
        await c.officeStore.account.signOut()
        #expect(!FileManager.default.fileExists(atPath: handoff.appendingPathComponent("account-backups").path))
    }
}

@MainActor
@Suite("Store: qué se guarda, cómo va, computadoras nuevas y salir de la cuenta")
struct StoreAccountSyncSettingsTests {
    fileprivate func known(_ store: AppStore, _ kind: SyncKind) async -> [SyncLedger.Entry] {
        guard let sync = store.accountSync else { return [] }
        return await sync.objects.known(kind)
    }

    /// La oficina con su sesión, su historial y su conversación guardados en la cuenta.
    fileprivate func saved(_ c: TwoComputers) async throws -> (project: Project, session: Session) {
        let (project, session) = try await c.officeProject()
        c.officeStore.history.ensureMarkdown(session: session, place: "tienda › main")
        c.officeStore.history.append(HistoryEntry(date: c.office.now, role: .user, text: "Hacé el checkout", agent: .claude),
                                     sessionId: session.id, agentName: "Claude")
        c.officeStore.projects.updateSession(session.id) {
            $0.agentSessionId = "conv-1"
            $0.lastActivityAt = c.office.now
        }
        let url = c.office.agents.claudeConfigDir.appendingPathComponent("projects")
            .appendingPathComponent(Handoff.claudeProjectFolder(project.path)).appendingPathComponent("conv-1.jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"type":"user"}"#.appending("\n").write(to: url, atomically: true, encoding: .utf8)
        await c.sync()
        return (project, session)
    }

    @Test("Desmarcar conversaciones o historial los saca de la cuenta y deja todo en la computadora")
    func unchecking() async throws { try await uncheckingFlow(TwoComputers()) }

    fileprivate func uncheckingFlow(_ c: TwoComputers) async throws {
        let (_, session) = try await saved(c)
        #expect(await known(c.officeStore, .conversation).count == 1)
        #expect(await !known(c.officeStore, .history).isEmpty)
        #expect(c.officeStore.account.syncStatus == .upToDate(c.office.now))

        c.office.defaults.set(false, forKey: AppSettings.saveConversationsKey)
        await c.officeStore.syncNow()
        #expect(await known(c.officeStore, .conversation).isEmpty)
        #expect(await !known(c.officeStore, .history).isEmpty)

        c.office.defaults.set(false, forKey: AppSettings.saveHistoryKey)
        await c.officeStore.syncNow()
        #expect(await known(c.officeStore, .history).isEmpty)
        #expect(FileManager.default.fileExists(atPath: c.officeStore.history.jsonlURL(session.id).path))

        c.office.defaults.set(true, forKey: AppSettings.saveHistoryKey)
        await c.officeStore.syncNow()
        #expect(await !known(c.officeStore, .history).isEmpty)
    }

    @Test("Sin «Proyectos y ajustes», esta computadora recibe los cambios de las otras pero no manda los suyos")
    func projectsOff() async throws {
        let c = try await TwoComputers()
        let (project, _) = try await c.officeProject()
        await c.sync()
        await c.houseStore.cloneAwayProject(project.id)
        await c.sync()
        c.office.defaults.set(false, forKey: AppSettings.saveProjectsKey)
        c.officeStore.projects.updateProject(project.id) { $0.name = "Tienda nueva" }
        c.houseStore.projects.updateProject(project.id) { $0.color = .purple }
        await c.sync()
        #expect(c.houseStore.project(project.id)?.name == "tienda")
        #expect(c.officeStore.project(project.id)?.color == .purple)
        c.office.defaults.set(true, forKey: AppSettings.saveProjectsKey)
        await c.sync()
        #expect(c.houseStore.project(project.id)?.name == "Tienda nueva")
    }

    @Test("Una computadora nueva pide entrar: llega un aviso que abre Ajustes › Cuenta, una sola vez; con la cuenta no se ofrece iCloud")
    func newComputer() async throws {
        let c = try await TwoComputers()
        #expect(c.officeStore.accountSyncActive)
        let world = TestWorld()
        world.useAccount(c.server, name: "MacBook")
        let laptop = world.makeStore()
        try await c.signIn(laptop)
        c.office.advance(61)
        await c.officeStore.syncNow()
        let post = try #require(c.office.notifier.posts.last)
        #expect(post.title == "Una computadora quiere entrar a tu cuenta")
        #expect(post.sessionId == AppStore.accountNotificationId)
        let count = c.office.notifier.posts.count
        c.office.advance(61)
        await c.officeStore.syncNow()
        #expect(c.office.notifier.posts.count == count)
    }

    @Test("Cuando entra una computadora nueva, las demás avisan; con el kit, lo dicen")
    func joined() async throws {
        let c = try await TwoComputers()
        c.office.advance(61)
        await c.officeStore.syncNow()
        let before = c.office.notifier.posts.count
        #expect(!c.office.notifier.posts.contains { $0.title == "Entró una computadora nueva a tu cuenta" }, "casa ya estaba")

        _ = try await c.third(name: "MacBook")
        c.office.advance(61)
        await c.officeStore.syncNow()
        let post = try #require(c.office.notifier.posts.last)
        #expect(post.title == "Entró una computadora nueva a tu cuenta")
        #expect(post.body == "«MacBook» la aprobó otra de tus computadoras. Si no fuiste vos, sacala en Ajustes › Cuenta.")
        #expect(post.sessionId == AppStore.accountNotificationId)
        let count = c.office.notifier.posts.count
        #expect(count > before)

        // Con el kit.
        let world = TestWorld()
        world.useAccount(c.server, name: "Mac prestada")
        let borrowed = world.makeStore()
        try await c.signIn(borrowed)
        await borrowed.account.recover(with: c.recoveryCode)
        #expect(borrowed.account.phase == .ready)
        c.office.advance(61)
        await c.officeStore.syncNow()
        #expect(c.office.notifier.posts.last?.body
            == "«Mac prestada» entró con el kit de recuperación. Si no fuiste vos, sacala en Ajustes › Cuenta y hacé un kit nuevo.")
        c.office.advance(61)
        await c.officeStore.syncNow()
        #expect(c.office.notifier.posts.count == count + 1)
    }

    @Test("Si se pide borrar la cuenta, las demás computadoras avisan una vez; si se cancela y se vuelve a pedir, otra vez")
    func deletionNotice() async throws {
        let c = try await TwoComputers()
        let title = { (store: AppStore) in "Tu cuenta se va a borrar el \(AccountModel.dateText(try #require(store.account.info?.deletionDueAt)))" }
        #expect(await c.houseStore.account.requestDeleteCode())
        #expect(await c.houseStore.account.deleteAccount(code: try #require(c.server.code(for: c.email))))

        c.office.advance(61)
        await c.officeStore.syncNow()
        let post = try #require(c.office.notifier.posts.last)
        #expect(post.title == (try title(c.officeStore)))
        #expect(post.body == "Si no lo pediste vos, cancelalo en Ajustes › Cuenta.")
        #expect(post.sessionId == AppStore.accountNotificationId)
        let count = c.office.notifier.posts.count
        c.office.advance(61)
        await c.officeStore.syncNow()
        #expect(c.office.notifier.posts.count == count, "una sola vez")

        await c.officeStore.account.cancelDeletion()
        c.office.advance(61)
        await c.officeStore.syncNow()
        #expect(await c.houseStore.account.requestDeleteCode())
        #expect(await c.houseStore.account.deleteAccount(code: try #require(c.server.code(for: c.email))))
        c.office.advance(61)
        await c.officeStore.syncNow()
        #expect(c.office.notifier.posts.count == count + 1)
    }

    @Test("Al salir de la cuenta se quitan las sesiones de otras computadoras y su historial; al volver a entrar reaparecen sin quitarse en ninguna")
    func signOut() async throws { try await signOutFlow(TwoComputers()) }

    fileprivate func signOutFlow(_ c: TwoComputers) async throws {
        let (project, session) = try await saved(c)
        await c.houseStore.cloneAwayProject(project.id)
        await c.sync()
        let branch = try #require(c.houseStore.project(project.id)?.branches.first)
        c.houseStore.requestNewSession(branchId: branch.id, kind: .claude)
        let own = try #require(c.houseStore.project(project.id)?.allSessions.first { $0.id != session.id })
        await c.sync()
        #expect(c.houseStore.sessionContext(session.id)?.session.elsewhere == c.officeDevice)
        #expect(FileManager.default.fileExists(atPath: c.houseStore.history.jsonlURL(session.id).path))

        await c.houseStore.account.signOut()
        #expect(c.houseStore.accountSync == nil)
        #expect(!c.houseStore.accountSyncActive)
        #expect(c.houseStore.sessionContext(session.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: c.houseStore.history.jsonlURL(session.id).path))
        #expect(c.houseStore.sessionContext(own.id)?.session.elsewhere == nil)
        // En lo que queda guardado no hay nada de la sesión de la oficina: ni sus campos, ni lo que se bajó, ni copias.
        let paths = c.house.paths
        let foreign = AppStore.ref(session.id)
        func mentions() -> Bool {
            let files = (FileManager.default.enumerator(atPath: paths.syncDir.path)?.allObjects as? [String]) ?? []
            return files.contains { name in
                (try? String(contentsOf: paths.syncDir.appendingPathComponent(name), encoding: .utf8))?.contains(foreign) == true
            }
        }
        #expect(await waitUntil { !mentions() })
        #expect(!FileManager.default.fileExists(atPath: paths.backupsDir.appendingPathComponent("history").path))
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: paths.backupsDir.path)) ?? []).filter { $0.hasPrefix("state-") }.isEmpty)

        // Mientras tanto, en la oficina le cambian el nombre a la sesión de casa: al volver, no se pisa.
        c.officeStore.renameText = "Renombrada en la oficina"
        c.officeStore.commitRename(RenameRequest(item: .session(own.id)))
        await c.officeStore.syncNow()

        // Vuelve a entrar y la oficina la aprueba.
        try await c.signIn(c.houseStore)
        guard case .awaitingApproval(let code, _) = c.houseStore.account.phase else { throw NotWaiting() }
        await c.officeStore.account.refresh()
        let invite = try #require(c.officeStore.account.invites.first)
        #expect(await c.officeStore.account.approve(invite, code: code))
        await c.houseStore.account.checkApproval()
        #expect(c.houseStore.accountSync != nil)
        await c.houseStore.account.refresh()
        await c.officeStore.account.refresh()
        await c.sync()
        await c.sync()
        #expect(c.houseStore.sessionContext(session.id)?.session.elsewhere == c.officeDevice)
        #expect(c.houseStore.history.load(session.id).map(\.text) == ["Hacé el checkout"])
        #expect(c.officeStore.sessionContext(session.id)?.session.elsewhere == nil)
        #expect(c.houseStore.sessionContext(own.id)?.session.elsewhere == nil)
        #expect(c.officeStore.sessionContext(own.id)?.session.elsewhere == c.houseDevice)
        #expect(c.houseStore.sessionContext(own.id)?.session.name == "Renombrada en la oficina")
        #expect(c.officeStore.sessionContext(own.id)?.session.name == "Renombrada en la oficina")
    }
}

/// Lo mismo contra el servidor de verdad: `havebee-api` corriendo en local. Solo con
/// `HAVEBEE_API_URL=http://127.0.0.1:8765 HAVEBEE_API_LOG=<havebee-api>/storage/logs/laravel.log` (el servidor
/// manda los mails a su registro). Usa unos 16 códigos de mail: el servidor deja pedir 30 por hora desde una IP.
@MainActor
@Suite("Store: dos computadoras contra el servidor de verdad", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["HAVEBEE_API_URL"] != nil))
struct StoreLiveServerTests {
    @Test("El historial de la oficina llega a casa")
    func history() async throws { try await StoreSessionFilesTests().historyArrivesFlow(TwoComputers(live: true)) }

    @Test("«Seguir acá»: la oficina la manda y casa la instala")
    func followHere() async throws { try await StoreFollowTests().followHereFlow(TwoComputers(live: true)) }

    @Test("Ida y vuelta sin stash")
    func roundTrip() async throws { try await StoreFollowTests().roundTripFlow(TwoComputers(live: true)) }

    @Test("«Seguir igual» con la oficina apagada")
    func followAnyway() async throws { try await StoreFollowTests().followAnywayFlow(TwoComputers(live: true)) }

    @Test("Dos piden la misma sesión")
    func twoAsk() async throws { try await StoreFollowTests().twoAskFlow(TwoComputers(live: true)) }

    @Test("Desmarcar historial y conversaciones los borra del servidor")
    func unchecking() async throws { try await StoreAccountSyncSettingsTests().uncheckingFlow(TwoComputers(live: true)) }

    @Test("Salir y volver a entrar")
    func signOut() async throws { try await StoreAccountSyncSettingsTests().signOutFlow(TwoComputers(live: true)) }
}

