import AppKit
import Foundation
import HiveCore
import Testing
@testable import HiveKit

/// Las imágenes para mostrar Havebee (README, web), con proyectos y charlas inventados. No es una prueba: corre solo
/// con `HIVE_SHOWCASE=<carpeta>`, en el idioma de la app (ver `scripts/imagenes.sh`).
@MainActor
@Suite("Imágenes para mostrar Havebee", .serialized, .enabled(if: ProcessInfo.processInfo.environment["HIVE_SHOWCASE"] != nil))
struct ShowcaseTests {
    @Test("Inicio: qué te espera en todos los proyectos")
    func home() async throws {
        let scene = try ShowcaseWorld()
        scene.store.select(nil)
        try await scene.picture("home", size: CGSize(width: 1280, height: 860))
    }

    @Test("Una sesión de Claude con los cambios de la rama al lado")
    func changes() async throws {
        let scene = try ShowcaseWorld()
        scene.open(.stock)
        try await scene.picture("session", panel: "changes")
    }

    @Test("Dos agentes a la vez")
    func beside() async throws {
        let scene = try ShowcaseWorld()
        scene.open(.stock)
        scene.store.viewBeside(scene.id(.tests))
        scene.open(.stock)
        try await scene.picture("side-by-side")
    }
}

/// Una mañana de trabajo inventada: seis proyectos con agentes en cada estado.
@MainActor
final class ShowcaseWorld {
    enum Chat: CaseIterable { case push, stock, tests, server, coupons, emails, refunds, hero, guide }

    let world = TestWorld()
    let store: AppStore
    let shop = GitRepo(name: "storefront")
    private let folders = TempDir("hive-muestra")
    let preferences = SnapshotDefaults()
    private let ids: [Chat: UUID]
    private static let spanish = AppLanguage.current == .spanish

    /// Lo inventado va en el idioma de la imagen.
    static func say(_ spanish: String, _ english: String) -> String { Self.spanish ? spanish : english }

    static func title(_ chat: Chat) -> String {
        switch chat {
        case .push: say("Notificaciones push", "Push notifications")
        case .stock: say("Validar stock en el checkout", "Check stock at checkout")
        case .tests: say("Tests de pagos que fallan", "Failing payment tests")
        case .server: "Terminal 1"
        case .coupons: say("Cupones con vencimiento", "Coupons that expire")
        case .emails: say("Traducir los mails", "Translate the emails")
        case .refunds: say("Reintegros parciales", "Partial refunds")
        case .hero: say("Portada nueva", "New landing hero")
        case .guide: say("Guía de instalación", "Install guide")
        }
    }

    init() throws {
        world.now = Snapshot.now
        Self.fill(shop)
        let folders = self.folders
        let ids = Dictionary(uniqueKeysWithValues: Chat.allCases.map { ($0, UUID()) })
        self.ids = ids
        func chat(_ chat: Chat, _ kind: SessionKind = .claude, minutes: Double, reply: String? = nil) -> Session {
            let date = Snapshot.now.addingTimeInterval(-minutes * 60)
            return Session(id: ids[chat]!, name: Self.title(chat), kind: kind, createdAt: date, agentSessionId: UUID().uuidString,
                           lastMessage: reply, lastActivityAt: date, autoNamed: false)
        }
        func project(_ name: String, _ color: TintColor, _ sessions: [Session], path: String? = nil, extra: [Branch] = []) -> Project {
            Project(name: name, path: path ?? folders.subdir(name).path, branches: [Branch(name: "main", mode: .main, sessions: sessions)] + extra,
                    color: color, icon: .initials, pinned: name == "storefront")
        }
        let coupons = Branch(name: "feature/coupons", mode: .worktree, worktreePath: folders.subdir("storefront-coupons").path, sessions: [
            chat(.coupons, minutes: 4, reply: Self.say("Listo: los cupones vencen y avisan antes. Los 38 tests pasan.",
                                                       "Done: coupons expire and warn first. All 38 tests pass.")),
            chat(.emails, .grok, minutes: 52, reply: Self.say("Traduje los 9 mails al inglés y al portugués.", "Translated all 9 emails to Spanish and Portuguese.")),
        ])
        let projects = [
            project("storefront", .amber, [chat(.stock, minutes: 2), chat(.tests, .codex, minutes: 9, reply: Self.say(
                "Eran dos fechas fijas en los tests. Los arreglé y pasan los 42.", "Two tests had hard-coded dates. Fixed: all 42 pass.")),
                                            chat(.server, .shell, minutes: 30)], path: shop.path, extra: [coupons]),
            project("mobile-app", .blue, [chat(.push, minutes: 1)]),
            project("payments-api", .purple, [chat(.refunds, .codex, minutes: 6)]),
            project("landing", .pink, [chat(.hero, minutes: 14, reply: Self.say("Cambié el título y la imagen. ¿Querés que pruebe otra versión?",
                                                                                 "New headline and image are in. Want me to try another version?"))]),
            project("docs", .teal, [chat(.guide, minutes: 95, reply: Self.say("La guía ya explica cómo instalar todo en una Mac nueva.",
                                                                              "The guide now covers setting up a new Mac."))]),
        ]
        try StateStore(file: world.paths.stateFile).save(HiveState(
            projects: projects, mainHeads: Dictionary(uniqueKeysWithValues: projects.map { ($0.id, "main") })))
        try FileManager.default.createDirectory(at: world.paths.usageDir, withIntermediateDirectories: true)
        try #"{"context_window":{"used_percentage":41}}"#
            .write(to: world.paths.usageDir.appendingPathComponent("\(ids[.stock]!.uuidString).json"), atomically: true, encoding: .utf8)
        store = world.makeStore()
        store.confirmedHeads = Set(projects.map(\.id))
        for id in ids.values { store.activate(id) }
        set(.stock, .working, doing: Self.say("Corriendo los tests del checkout", "Running the checkout tests"))
        set(.tests, .waiting, unseen: true)
        set(.server, .idle)
        set(.coupons, .waiting, unseen: true)
        set(.emails, .idle)
        set(.refunds, .working, doing: Self.say("Editando RefundService.php", "Editing RefundService.php"))
        set(.hero, .waiting, unseen: true)
        set(.guide, .idle)
        try askPermission()
    }

    func id(_ chat: Chat) -> UUID { ids[chat]! }
    func open(_ chat: Chat) { store.select(.session(id(chat))) }

    func set(_ chat: Chat, _ status: SessionStatus, unseen: Bool = false, doing: String? = nil) {
        guard let rt = store.runtimes[id(chat)] else { return }
        rt.hooksSeen = true
        if rt.kind == .codex { rt.turnSignal = status == .working ? .working : .done }
        rt.status = status
        rt.unseen = unseen
        rt.activityText = doing
        rt.workingSince = Snapshot.now.addingTimeInterval(-134)
    }

    /// Claude pide correr las migraciones, y se contesta desde el Inicio.
    private func askPermission() throws {
        let payload: JSONValue = ["tool_name": "Bash", "tool_input": [
            "command": "php artisan migrate --path=database/migrations/push", "description": .string(Self.say("Crea la tabla de avisos", "Creates the notifications table"))]]
        let rt = try #require(store.runtimes[id(.push)]), key = PermissionRequestKey(payload: payload)
        set(.push, .attention, unseen: true)
        rt.permissionOffers = [PermissionOffer(
            id: UUID(), details: try #require(PermissionDetails(payload: payload, directory: "/")), key: key,
            notice: AgentEventInterpreter.permissionText(toolName: key.toolName, input: key.input, cwd: nil),
            expires: Snapshot.now.addingTimeInterval(500), isAnnounced: true)]
    }

    /// Quien corre las pruebas no tiene el ícono de Havebee.
    static func useAppIcon() {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        NSApplication.shared.applicationIconImage = NSImage(contentsOf: root.appendingPathComponent("Resources/AppIcon.png"))
    }

    /// Guarda la ventana entera en `HIVE_SHOWCASE`, en oscuro y en claro.
    func picture(_ name: String, panel: String = "", size: CGSize = CGSize(width: 1280, height: 760)) async throws {
        let folder = try #require(ProcessInfo.processInfo.environment["HIVE_SHOWCASE"])
        Self.useAppIcon()
        await store.refreshGitNow()
        // La primera ventana es para escribir en la terminal, que muestra lo que tenía al abrirse.
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, nil), (.darkAqua, ""), (.aqua, "-light")] {
            let window = try await WindowBench.window(of: store, now: Snapshot.now, defaults: preferences.defaults, appearance: appearance,
                                                      size: size, panel: panel, active: true)
            defer { window.close() }
            window.styleMask.insert(.fullSizeContentView)
            window.setContentSize(size)
            try await Task.sleep(for: .milliseconds(1200))
            guard let suffix else {
                for (chat, text) in [(Chat.stock, Self.claude), (.tests, Self.codex)] {
                    guard let terminal = store.runtimes[id(chat)]?.terminal else { continue }
                    let size = terminal.terminalDimensions
                    terminal.feed(text: "\u{1B}[?25l\u{1B}[2J\u{1B}[H" + text.replacingOccurrences(of: "\n", with: "\r\n"))
                    if chat == .stock { terminal.feed(text: Self.claudePrompt(rows: size.rows, columns: size.cols)) }
                }
                try await Task.sleep(for: .milliseconds(200))
                continue
            }
            let image = try WindowBench.image(of: window, terminals: true)
            try Self.lightUp(window, in: image)
            try image.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(Self.say("es", "en"))\(suffix).png"))
        }
    }
}

extension ShowcaseWorld {
    /// Los tres botones de la ventana, con el color de la que se está usando: fuera de la pantalla macOS los deja grises.
    static func lightUp(_ window: NSWindow, in image: NSBitmapImageRep) throws {
        let frame = try #require(window.contentView?.superview)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        for (kind, color) in [(NSWindow.ButtonType.closeButton, NSColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1)),
                              (.miniaturizeButton, NSColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: 1)),
                              (.zoomButton, NSColor(srgbRed: 0.16, green: 0.78, blue: 0.25, alpha: 1))] {
            let button = try #require(window.standardWindowButton(kind)), place = button.convert(button.bounds, to: frame)
            let y = frame.isFlipped ? frame.bounds.height - place.midY : place.midY
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: place.midX - 7, y: y - 7, width: 14, height: 14)).fill()
        }
    }
}

/// Lo que se lee en las terminales y en los archivos: inventado, con el aspecto de cada programa.
extension ShowcaseWorld {
    private static func color(_ r: Int, _ g: Int, _ b: Int, _ text: String) -> String { "\u{1B}[38;2;\(r);\(g);\(b)m\(text)\u{1B}[39m" }
    private static func dim(_ text: String) -> String { "\u{1B}[2m\(text)\u{1B}[22m" }
    private static func bold(_ text: String) -> String { "\u{1B}[1m\(text)\u{1B}[22m" }
    private static func green(_ text: String) -> String { color(78, 186, 101, text) }

    static var claude: String {
        let dot = green("⏺"), star = color(215, 119, 87, "✻")
        return """
        \(dim(">")) \(say("Si no alcanza el stock, el checkout tiene que avisar antes de cobrar", "If there isn't enough stock, checkout should say so before charging"))

        ⏺ \(say("Miro cómo se arma el pedido hoy.", "Let me look at how the order is built today."))

        \(dot) \(bold("Read"))(app/Services/Checkout.php)
          ⎿  \(say("84 líneas leídas", "Read 84 lines"))

        \(dot) \(bold("Update"))(app/Services/Checkout.php)
          ⎿  \(say("5 líneas agregadas, 1 sacada", "Added 5 lines, removed 1 line"))
             \(dim("21"))      foreach ($cart->items as $item) {
             \(green("22 +        if ($item->product->stock < $item->quantity) {"))
             \(green("23 +            throw new OutOfStock($item->product);"))
             \(green("24 +        }"))
             \(dim("25"))          $order->add($item);
             \(dim("26"))      }

        ⏺ \(say("Ahora se frena antes de cobrar. Sumo un test con la última unidad.", "Now it stops before charging. Adding a test for the last unit."))

        \(dot) \(bold("Write"))(tests/Feature/OutOfStockTest.php)
          ⎿  \(say("31 líneas escritas", "Wrote 31 lines"))

        ⏺ \(bold("Bash"))(php artisan test --filter=Checkout)
          ⎿  \(say("Corriendo…", "Running…"))

        \(star) \(color(215, 119, 87, say("Probando…", "Testing…"))) \(dim(say("(2m 14s · esc para interrumpir)", "(2m 14s · esc to interrupt)")))

        """
    }

    /// Dónde se escribe, abajo de todo.
    static func claudePrompt(rows: Int, columns: Int) -> String {
        let line = dim(String(repeating: "─", count: columns))
        return "\u{1B}[\(rows - 3);1H\(line)\u{1B}[\(rows - 2);1H> \u{1B}[\(rows - 1);1H\(line)\u{1B}[\(rows);1H"
            + color(175, 135, 255, "  ⏵⏵ " + say("acepta las ediciones", "accept edits on")) + dim(say(" (shift+tab para cambiar)", " (shift+tab to cycle)"))
    }

    static var codex: String {
        """
        \(bold("›")) \(say("Los tests de pagos fallan desde ayer, ¿por qué?", "Payment tests have been failing since yesterday. Why?"))

        \(dim("•")) \(bold(say("Corrí", "Ran"))) php artisan test --filter=Payment
          \(dim("└")) \(say("Tests: 2 fallaron, 40 pasaron", "Tests: 2 failed, 40 passed"))

        \(dim("•")) \(say("Los dos comparan con el 30 de septiembre escrito a mano. Cuando cambió", "Both compare against a hard-coded September 30. When the month"))
          \(say("el mes, dejaron de coincidir.", "changed, they stopped matching."))

        \(dim("•")) \(bold(say("Edité", "Edited"))) tests/Feature/PaymentTest.php \(green("(+4")) \(color(224, 108, 117, "-2)"))

        \(dim("•")) \(bold(say("Corrí", "Ran"))) php artisan test --filter=Payment
          \(dim("└")) \(green(say("Tests: 42 pasaron", "Tests: 42 passed")))

        \(dim("•")) \(say("Eran dos fechas fijas en los tests. Los arreglé y pasan los 42.", "Two tests had hard-coded dates. Fixed: all 42 pass."))

        \(bold("›")) 
        """
    }

    /// El repo de la tienda, con lo que Claude ya cambió.
    fileprivate static func fill(_ repo: GitRepo) {
        repo.write("app/Services/Checkout.php", """
        <?php

        namespace App\\Services;

        class Checkout
        {
            public function order(Cart $cart): Order
            {
                $order = new Order($cart->customer);

                foreach ($cart->items as $item) {
                    $order->add($item);
                }

                return $order;
            }
        }

        """)
        repo.write("resources/views/cart.blade.php", "<x-cart />\n")
        repo.write("composer.json", "{\"name\": \"acme/storefront\"}\n")
        repo.commit("Cart and checkout")
        _ = repo.addRemote()
        repo.sh("git remote set-url origin git@github.com:acme/storefront.git")
        repo.write("app/Services/Checkout.php", """
        <?php

        namespace App\\Services;

        class Checkout
        {
            public function order(Cart $cart): Order
            {
                $order = new Order($cart->customer);

                foreach ($cart->items as $item) {
                    if ($item->product->stock < $item->quantity) {
                        throw new OutOfStock($item->product);
                    }

                    $order->add($item);
                }

                return $order;
            }
        }

        """)
        repo.write("app/Exceptions/OutOfStock.php", "<?php\n\nclass OutOfStock extends Exception {}\n")
        repo.write("tests/Feature/OutOfStockTest.php", "<?php\n\nit('stops before charging', function () {\n});\n")
        repo.write("resources/views/cart.blade.php", "<x-cart :warn=\"true\" />\n")
    }
}
