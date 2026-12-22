import AppKit
import Foundation
import HiveCore
import SwiftUI
import Testing
@testable import HiveKit

/// Un updater de mentira: guarda lo que le piden y deja avisar cuándo cambia `canCheckForUpdates`.
@MainActor
private final class FakeUpdater: AppUpdating {
    var canCheckForUpdates = true
    var automaticallyChecksForUpdates = true
    var automaticallyDownloadsUpdates = true
    var checks = 0
    var onCanCheck: (@MainActor (Bool) -> Void)?

    func checkForUpdates() { checks += 1 }
    func observeCanCheck(_ change: @escaping @MainActor (Bool) -> Void) { onCanCheck = change }
    var installs = 0
    var onReady: (@MainActor (String?) -> Void)?
    func observeReady(_ change: @escaping @MainActor (String?) -> Void) { onReady = change }
    func installAndRelaunch() { installs += 1 }
}

/// Como el de verdad, pero sin Sparkle: la versión lista la lleva `ReadyUpdate`.
@MainActor
private final class HoldingUpdater: AppUpdating {
    let ready = ReadyUpdate()
    var canCheckForUpdates = false
    var automaticallyChecksForUpdates = true
    var automaticallyDownloadsUpdates = true

    func checkForUpdates() {}
    func observeCanCheck(_ change: @escaping @MainActor (Bool) -> Void) {}
    func observeReady(_ change: @escaping @MainActor @Sendable (String?) -> Void) { ready.observe(change) }
    func installAndRelaunch() { ready.install() }
}

@MainActor
private final class Work {
    var isRunning = true
}

@MainActor
@Suite("Actualizaciones")
struct AppUpdatesTests {
    @Test("Sin updater (swift run, tests) no hay nada que mostrar ni que buscar")
    func unavailable() {
        let updates = AppUpdates()
        #expect(!updates.isAvailable)
        #expect(!updates.canCheck)
        updates.checkForUpdates()
        updates.setAutomaticChecks(true)
        #expect(!updates.automaticChecks)
    }

    @Test("Conectado: el menú y los ajustes siguen al updater")
    func connected() {
        let fake = FakeUpdater()
        let updates = AppUpdates()
        updates.connect(fake)
        #expect(updates.isAvailable && updates.canCheck)
        #expect(updates.automaticChecks && updates.automaticDownloads)

        updates.checkForUpdates()
        #expect(fake.checks == 1)
        // Mientras busca o instala, «Buscar actualizaciones…» queda apagado.
        fake.onCanCheck?(false)
        #expect(!updates.canCheck)
        fake.onCanCheck?(true)
        #expect(updates.canCheck)

        updates.setAutomaticDownloads(false)
        #expect(!fake.automaticallyDownloadsUpdates && !updates.automaticDownloads)
        updates.setAutomaticChecks(false)
        #expect(!fake.automaticallyChecksForUpdates && !updates.automaticChecks)
    }

    /// Con la 0.2.0 ya bajada.
    private func ready() -> (fake: FakeUpdater, updates: AppUpdates) {
        let fake = FakeUpdater(), updates = AppUpdates()
        updates.connect(fake)
        fake.onReady?("0.2.0")
        return (fake, updates)
    }

    @Test("Una versión bajada queda a la vista hasta que se instala; si la instalación se cae, desaparece")
    func readyVersion() {
        let fake = FakeUpdater(), updates = AppUpdates()
        updates.connect(fake)
        #expect(updates.readyVersion == nil)
        updates.installAndRelaunch(RestartSummary()) { _, _ in true }
        updates.restartNow()
        #expect(fake.installs == 0, "sin nada bajado no hay nada que instalar")

        fake.onReady?("0.2.0")
        #expect(updates.readyVersion == "0.2.0")
        updates.restartWhenCalm { false }
        fake.onReady?(nil)
        #expect(updates.readyVersion == nil && !updates.waitsForCalm)
    }

    @Test("La versión que Sparkle retiene: se avisa llegue antes o después de conectar, se instala más de una vez y se suelta si se cae")
    func holding() {
        let updater = HoldingUpdater(), updates = AppUpdates()
        var installs: [String] = []
        // Terminó de bajar antes de que la app se conectara.
        updater.ready.hold("0.2.0") { installs.append("0.2.0") }
        updates.connect(updater)
        #expect(updates.readyVersion == "0.2.0")
        // La salida se canceló y se vuelve a pedir: el mismo bloque sirve.
        updates.restartNow()
        updates.restartCancelled()
        updates.restartNow()
        #expect(installs == ["0.2.0", "0.2.0"])

        // La instalación se cayó: no queda nada para instalar, aunque se pida.
        updater.ready.drop()
        #expect(updates.readyVersion == nil && updates.pendingRestart() == nil)
        updates.restartNow()
        updater.ready.install()
        #expect(installs.count == 2)
        // Una búsqueda que falla sin nada retenido no cambia nada, y la próxima versión se avisa.
        updater.ready.drop()
        updater.ready.hold("0.2.1") { installs.append("0.2.1") }
        #expect(updates.readyVersion == "0.2.1")
        updates.restartNow()
        #expect(installs.last == "0.2.1")
    }

    @Test("«Instalar y reiniciar» del menú pregunta antes de avisarle al instalador: cancelar no deja nada pedido")
    func fromMenu() {
        let (fake, updates) = ready()
        var asked: [String] = []
        let working = RestartSummary(resuming: ["Stock"], lost: ["npm"])
        updates.installAndRelaunch(working) { version, cost in
            asked.append("\(version): \(cost)")
            return false
        }
        #expect(asked == ["0.2.0: Se corta y no vuelve solo: «npm».\nSe corta y se retoma al abrirla: «Stock»."])
        // El instalador no se enteró: el próximo ⌘Q cierra la app y no la reabre.
        #expect(fake.installs == 0 && updates.pendingRestart() == nil)
        updates.installAndRelaunch(working) { _, _ in true }
        // Y la salida ya no pregunta de nuevo.
        #expect(fake.installs == 1 && updates.pendingRestart() == .now)

        // Sin nada que cortar no pregunta.
        updates.restartCancelled()
        updates.installAndRelaunch(RestartSummary()) { _, _ in asked.append("de más"); return false }
        #expect(fake.installs == 2 && asked.count == 1)
    }

    @Test("«Reiniciar ahora» no vuelve a preguntar al salir, pero solo por un minuto")
    func restartNow() {
        let (fake, updates) = ready()
        let now = Date()
        updates.restartNow(at: now)
        #expect(fake.installs == 1)
        #expect(updates.pendingRestart(now: now.addingTimeInterval(5)) == .now)
        // Si la app nunca se cerró, un ⌘Q de más tarde pregunta.
        #expect(updates.pendingRestart(now: now.addingTimeInterval(61)) == nil)
        // Si la instalación se cayó, tampoco queda pedido.
        fake.onReady?(nil)
        #expect(updates.pendingRestart(now: now.addingTimeInterval(5)) == nil)
    }

    @Test("«Cuando nadie esté trabajando» espera diez segundos de calma y se puede cancelar")
    func waitsForCalm() {
        let (fake, updates) = ready()
        let start = Date()
        func after(_ seconds: TimeInterval) { updates.checkCalm(now: start.addingTimeInterval(seconds), inFront: false, idle: 0) }
        let work = Work()
        updates.restartWhenCalm { work.isRunning }
        #expect(updates.waitsForCalm)
        after(0)
        after(30)
        #expect(fake.installs == 0)
        work.isRunning = false
        after(31)
        after(40)
        #expect(fake.installs == 0)
        after(41)
        #expect(fake.installs == 1 && updates.pendingRestart(now: start.addingTimeInterval(41)) == .whenCalm)
        // Ya se pidió: no se pide de nuevo mientras cierra.
        after(50)
        #expect(fake.installs == 1)

        // Justo arrancó algo y la salida se canceló: vuelve a esperar otra calma entera.
        updates.restartCancelled()
        after(51)
        after(55)
        #expect(fake.installs == 1)
        after(61)
        #expect(fake.installs == 2)

        updates.restartCancelled()
        updates.stopWaiting()
        after(70)
        after(100)
        #expect(fake.installs == 2 && !updates.waitsForCalm)
    }

    @Test("Con Havebee al frente espera dos minutos sin que toques nada; al irte a otra app, diez segundos")
    func calmInFront() {
        let (fake, updates) = ready()
        let start = Date()
        func after(_ seconds: TimeInterval, inFront: Bool = true, idle: TimeInterval) {
            updates.checkCalm(now: start.addingTimeInterval(seconds), inFront: inFront, idle: idle)
        }
        updates.restartWhenCalm { false }
        after(0, idle: 0)
        // Leyendo un diff: cada tanto movés la rueda.
        after(100, idle: 11)
        after(140, idle: 50)
        after(209, idle: 119)
        #expect(fake.installs == 0)
        // Pasaste a otra app: lo que tocás ahí no cuenta, pero no se reinicia apenas te vas.
        after(212, idle: 0)
        after(213, inFront: false, idle: 0)
        after(221, inFront: false, idle: 0)
        #expect(fake.installs == 0)
        after(222, inFront: false, idle: 0)
        #expect(fake.installs == 1)

        updates.restartCancelled()
        after(300, idle: 5)
        after(414, idle: 119)
        #expect(fake.installs == 1)
        after(420, idle: 125)
        #expect(fake.installs == 2)
        updates.stopWaiting()
    }

    @Test("Un pedido a medio escribir frena el reinicio hasta que lo mandás")
    func waitsForDraft() async throws {
        let (fake, updates) = ready()
        let demo = try await DemoData()
        let start = Date()
        func after(_ seconds: TimeInterval) { updates.checkCalm(now: start.addingTimeInterval(seconds), inFront: false, idle: 0) }
        demo.store.userInput(demo.claude.id, Array("Quiero que cambies el checkout para que ".utf8)[...])
        updates.restartWhenCalm { demo.store.isBusyForRestart }
        after(0)
        after(11)
        #expect(fake.installs == 0)
        demo.store.userInput(demo.claude.id, [0x03])
        after(12)
        after(22)
        #expect(fake.installs == 1)
        updates.stopWaiting()
    }

    @Test("El teclado vuelve a la app que estabas usando, una sola vez y solo recién reiniciada")
    func quietRelaunch() throws {
        let preferences = SnapshotDefaults(), now = Date()
        // No la de las pruebas: macOS puede no haberla registrado todavía, y entonces no tiene número de proceso.
        let other = try #require(NSWorkspace.shared.runningApplications.first { $0.processIdentifier > 0 })
        QuietRelaunch.remember(other, now: now, defaults: preferences.defaults)
        #expect(QuietRelaunch.takeApp(now: now.addingTimeInterval(20), defaults: preferences.defaults)?.processIdentifier == other.processIdentifier)
        #expect(QuietRelaunch.takeApp(now: now.addingTimeInterval(21), defaults: preferences.defaults) == nil)
        QuietRelaunch.remember(other, now: now, defaults: preferences.defaults)
        #expect(QuietRelaunch.takeApp(now: now.addingTimeInterval(QuietRelaunch.window + 1), defaults: preferences.defaults) == nil)
    }

    @Test("El botón solo ocupa lugar cuando hay una versión lista, y se lee en el riel y en el árbol")
    func button() async throws {
        let (_, updates) = ready()
        let store = TestWorld().makeStore()
        let preferences = SnapshotDefaults()
        for (compact, size) in [(true, CGSize(width: 72, height: 80)), (false, CGSize(width: 256, height: 40))] {
            let empty = NSHostingView(rootView: UpdateReadyButton(updates: AppUpdates(), compact: compact,
                                                                         insets: EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0)).environment(store))
            #expect(empty.fittingSize.height == 0)
            let name = "version-lista-\(compact ? "riel" : "arbol")"
            for waiting in [false, true] {
                if waiting { updates.restartWhenCalm { true } } else { updates.stopWaiting() }
                let button = UpdateReadyButton(updates: updates, compact: compact).environment(store)
                #expect(NSHostingView(rootView: button).fittingSize.width <= size.width)
                let reps = await Snapshot.render(button, size: size, name: name + (waiting ? "-esperando" : ""), defaults: preferences.defaults)
                #expect(reps.count == 2 && reps.allSatisfy { Snapshot.distinctColors($0) > 3 })
            }
        }
        updates.stopWaiting()
    }

    @Test("Las opciones dicen qué se corta y qué vuelve")
    func options() async throws {
        let (_, updates) = ready()
        let demo = try await DemoData()
        demo.store.userInput(demo.claude.id, [13])
        demo.store.userInput(demo.claude.id, Array("Y después corré los tests".utf8)[...])
        demo.store.gitOperations = 1
        let size = CGSize(width: 300, height: 400)
        for waiting in [false, true] {
            if waiting { updates.restartWhenCalm { true } }
            let popover = UpdateReadyPopover(version: "0.2.0", updates: updates) {}.environment(demo.store)
            #expect(NSHostingView(rootView: popover).fittingSize.height < size.height)
            let reps = await Snapshot.render(popover, size: size, name: "version-lista-opciones" + (waiting ? "-esperando" : ""),
                                             defaults: demo.defaults)
            #expect(reps.count == 2 && reps.allSatisfy { Snapshot.distinctColors($0) > 3 })
        }
        updates.stopWaiting()
    }

    @Test("La versión instalada: «0.2.0 (412)»")
    func versionText() {
        #expect(AppUpdates.versionText(["CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "412"]) == "0.2.0 (412)")
        #expect(AppUpdates.versionText(["CFBundleShortVersionString": "0.2.0"]) == "0.2.0")
        #expect(AppUpdates.versionText([:]) == nil)
        #expect(AppUpdates.versionText(nil) == nil)
    }

    @Test("Info.plist: Havebee, el mismo identificador y Sparkle apuntando a havebee.com")
    func infoPlist() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Resources/Info.plist").standardizedFileURL
        let plist = try #require(NSDictionary(contentsOf: url) as? [String: Any])
        #expect(plist["CFBundleName"] as? String == "Havebee")
        #expect(plist["CFBundleDisplayName"] as? String == "Havebee")
        #expect(plist["CFBundleExecutable"] as? String == "Havebee")
        // Ajustes y permiso de avisos dependen del identificador: no cambia con el nombre.
        #expect(plist["CFBundleIdentifier"] as? String == "com.lucianosanchez.hive")
        #expect(plist["SUFeedURL"] as? String == "https://havebee.com/downloads/appcast.xml")
        let key = try #require(plist["SUPublicEDKey"] as? String)
        #expect(Data(base64Encoded: key)?.count == 32, "clave pública EdDSA de 32 bytes")
        #expect(plist["SUEnableAutomaticChecks"] as? Bool == true)
    }

    @Test("Micrófono: lo que corre en las terminales (la voz de Claude) lo puede pedir")
    func microphone() throws {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Resources").standardizedFileURL
        let plist = try #require(NSDictionary(contentsOf: resources.appendingPathComponent("Info.plist")) as? [String: Any])
        // Sin este texto, macOS niega el micrófono sin preguntar; sin el entitlement, el hardened runtime también.
        let usage = try #require(plist["NSMicrophoneUsageDescription"] as? String)
        #expect(usage.contains("Claude"))
        let entitlements = try #require(NSDictionary(contentsOf: resources.appendingPathComponent("Havebee.entitlements")) as? [String: Any])
        #expect(entitlements["com.apple.security.device.audio-input"] as? Bool == true)
        #expect(entitlements.count == 1, "solo el micrófono: nada más que la app no use")
    }
}
