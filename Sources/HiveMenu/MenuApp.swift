import AppKit
import HiveCore

/// Muestra cuántos trabajan y cuántos te esperan. Se va cuando vuelve Havebee o cuando ya no corre nada.
@MainActor
final class MenuApp: NSObject, NSApplicationDelegate {
    private let place: GuardianPlace
    /// Havebee.app, y su identificador.
    private let app: URL?
    private let identifier: String?
    /// Para las pruebas: todo menos el ícono.
    private let isHidden: Bool
    private var item: NSStatusItem?
    private var works: [GuardedWork] = []
    private var timer: Timer?
    private var isReading = false
    private var emptyReads = 0

    /// `arguments`: el programa, la carpeta del guardián y Havebee.app. nil si falta algo o ya hay otro ícono.
    init?(_ arguments: [String], environment: [String: String]) {
        guard arguments.count > 2, let place = GuardianPlace(directory: URL(fileURLWithPath: arguments[1])) else { return nil }
        self.place = place
        app = arguments[2].hasSuffix(".app") ? URL(fileURLWithPath: arguments[2]) : nil
        identifier = app.flatMap { Bundle(url: $0)?.bundleIdentifier }
        isHidden = environment["HAVEBEE_MENU_HIDDEN"] != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(leaveIfHavebeeIsBack), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.read() } }
        read()
    }

    @objc private func leaveIfHavebeeIsBack() {
        guard let identifier, NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains(where: { !$0.isTerminated }) else { return }
        exit(0)
    }

    private func read() {
        leaveIfHavebeeIsBack()
        guard !isReading else { return }
        isReading = true
        place.read { [weak self] works in
            guard let self else { return }
            isReading = false
            // Uno que tarda en contestar no es que no haya nada.
            if let works { show(works) }
        }
    }

    private func show(_ works: [GuardedWork]) {
        // Dos veces seguidas: una sola puede ser que justo se estaba abriendo otra cosa.
        emptyReads = works.isEmpty ? emptyReads + 1 : 0
        guard emptyReads < 2 else { exit(0) }
        guard !works.isEmpty, works != self.works || item == nil else { return }
        self.works = works
        guard !isHidden else { return }
        let item = item ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        let summary = GuardedWork.summary(works)
        item.button?.image = MenuLook.icon
        item.button?.imagePosition = .imageLeading
        item.button?.attributedTitle = MenuLook.title(works)
        item.button?.toolTip = "Havebee: \(summary)"
        item.button?.setAccessibilityLabel("Havebee: \(summary)")
        item.menu = MenuLook.menu(works, target: self, open: #selector(openHavebee), cut: #selector(cutEverything))
    }

    @objc private func openHavebee() {
        guard let app = app ?? identifier.flatMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }) else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func cutEverything() {
        let alert = NSAlert()
        alert.messageText = String(localized: "¿Cortar todo lo que está corriendo?")
        alert.informativeText = String(localized: "Los agentes guardan la conversación antes de cerrarse. Los comandos hay que volver a arrancarlos.")
        alert.addButton(withTitle: String(localized: "Cortar todo"))
        alert.addButton(withTitle: String(localized: "Cancelar"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        place.finish(works)
    }
}

/// Cómo se ve el ícono y qué dice su menú.
@MainActor
enum MenuLook {
    /// El hexágono de Havebee, del color que use la barra.
    static let icon: NSImage? = {
        let image = NSImage(systemSymbolName: "hexagon.fill", accessibilityDescription: "Havebee")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        image?.isTemplate = true
        return image
    }()

    /// Cuántos trabajan; y con una mano, cuántos te esperan.
    static func title(_ works: [GuardedWork]) -> NSAttributedString {
        let working = works.filter { $0.state == .working }.count, waiting = works.count - working
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let title = NSMutableAttributedString(string: working > 0 ? " \(working)" : "", attributes: [.font: font])
        if waiting > 0 {
            title.append(NSAttributedString(string: " ", attributes: [.font: font]))
            if let hand = NSImage(systemSymbolName: "hand.raised.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .medium)) {
                hand.isTemplate = true
                let attachment = NSTextAttachment()
                attachment.image = hand
                title.append(NSAttributedString(attachment: attachment))
            }
            title.append(NSAttributedString(string: "\(waiting)", attributes: [.font: font]))
        }
        return title
    }

    static func menu(_ works: [GuardedWork], target: AnyObject, open: Selector, cut: Selector) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: GuardedWork.summary(works), action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        // Primero lo que te espera.
        let sorted = works.filter { $0.state == .waiting } + works.filter { $0.state == .working }
        for work in sorted.prefix(12) {
            let name = work.name.count > 50 ? work.name.prefix(49) + "…" : work.name
            let item = menu.addItem(withTitle: work.state == .waiting ? String(localized: "\(name): te espera") : String(localized: "\(name): trabajando"),
                                    action: open, keyEquivalent: "")
            item.target = target
        }
        if sorted.count > 12 { menu.addItem(withTitle: String(localized: "y \(sorted.count - 12) más"), action: nil, keyEquivalent: "") }
        menu.addItem(.separator())
        for (title, action) in [(String(localized: "Abrir Havebee"), open), (String(localized: "Cortar todo…"), cut)] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = target
        }
        return menu
    }
}
