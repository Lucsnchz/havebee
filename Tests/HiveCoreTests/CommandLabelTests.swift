import Foundation
import Testing
@testable import HiveCore

@Suite("Qué dice la pestaña de lo que corre")
struct CommandLabelTests {
    @Test("Lo que escribiste, no el programa que lo corre", arguments: [
        (["npm run dev", "", "", ""], "npm run dev"),
        (["npm exec vite"], "npm exec vite"),
        (["node", "/opt/homebrew/bin/yarn.js", "dev"], "yarn dev"),
        (["node", "/Users/a/.nvm/versions/node/v24/lib/node_modules/pnpm/bin/pnpm.cjs", "dev"], "pnpm dev"),
        (["node", "/code/web/node_modules/.bin/vite", "--host"], "vite"),
        (["node", "--inspect", "server.js"], "node server.js"),
        (["php", "artisan", "serve", "--port=8001"], "php artisan serve"),
        (["/opt/homebrew/bin/php8.4", "artisan", "test"], "php artisan test"),
        (["php", "/usr/local/bin/composer", "install"], "composer install"),
        (["php", "/usr/local/bin/composer", "require", "laravel/pint"], "composer require laravel/pint"),
        (["php", "vendor/bin/pint"], "pint"),
        (["php", "-S", "localhost:8000", "-t", "public"], "php -S localhost:8000"),
        (["/Library/Developer/Python.app/Contents/MacOS/Python", "manage.py", "runserver"], "python manage.py runserver"),
        (["python3", "-m", "http.server", "8000"], "python -m http.server 8000"),
        (["/bin/bash", "./deploy.sh", "produccion"], "deploy.sh produccion"),
        (["bun", "run", "dev"], "bun run dev"),
        (["docker", "compose", "up"], "docker compose up"),
        (["tail", "-f", "/code/web/storage/logs/laravel.log"], "tail -f laravel.log"),
        (["vim", "app/Models/Order.php"], "vim app/Models/Order.php"),
        (["ssh", "forge@servidor"], "ssh forge@servidor"),
        (["sleep", "30"], "sleep 30"),
        (["make", "a", "b", "c", "d", "e"], "make a b c"),
    ])
    func label(arguments: [String], expected: String) {
        #expect(CommandLabel.text(arguments) == expected)
    }

    @Test("Nada que pueda ser una clave", arguments: [
        (["env", "API_KEY=abc", "npm", "run", "dev"], "npm run dev"),
        (["make", "TOKEN=abc123", "build"], "make build"),
        (["node", "/code/node_modules/.bin/cross-env", "SECRET=abc", "vite"], "cross-env vite"),
        (["mysql", "-uroot", "-phunter2", "tienda"], "mysql"),
        (["curl", "https://ana:hunter2@api.tienda.com/v1?token=abc"], "curl api.tienda.com"),
        (["curl", "ana:hunter2@api.tienda.com"], "curl"),
        (["psql", "postgres://ana:hunter2@db.tienda.com:5432/web"], "psql db.tienda.com"),
        (["stripe", "login", "sk_live_abc"], "stripe login"),
        (["deploy", "ghp_a1b2"], "deploy"),
        (["deploy", "a8f5f167f44f4964e6c998dee827110c"], "deploy"),
        (["redis-cli", "AUTH", "hunter2"], "redis-cli"),
        (["vault", "kv", "hunter2"], "vault"),
        (["sshpass", "hunter2"], "sshpass"),
        (["php", "artisan", "token:create", "hunter2"], "php artisan"),
        (["openssl", "passwd", "hunter2"], "openssl"),
        (["sh", "-c", "curl -H 'Authorization: Bearer hunter2'"], "sh"),
        (["node", "-e", "login('hunter2')"], "node"),
        (["echo", "mi clave es hunter2"], "echo"),
        (["git", "commit", "-m", "hunter2"], "git commit"),
    ])
    func secrets(arguments: [String], expected: String) {
        #expect(CommandLabel.text(arguments) == expected)
    }

    @Test("Corto, y nada cuando es el propio shell")
    func limits() throws {
        #expect(CommandLabel.text([]) == nil)
        #expect(CommandLabel.text([""]) == nil)
        #expect(CommandLabel.text(["-zsh"]) == nil)
        let long = try #require(CommandLabel.text(["programa", "un-argumento-largo-uno", "un-argumento-largo-dos", "tres"]))
        #expect(long == "programa un-argumento-largo-uno")
        #expect(CommandLabel.text([String(repeating: "a", count: 90)])?.count == 40)
    }

    @Test("Lee los argumentos y nunca las variables, que vienen detrás")
    func parsing() {
        var bytes = withUnsafeBytes(of: Int32(3)) { Array($0) }
        bytes += Array("/usr/bin/php\0\0\0\0php\0artisan\0serve\0API_KEY=hunter2\0HOME=/Users/ana\0".utf8)
        #expect(ProcessArguments.parse(bytes) == ["php", "artisan", "serve"])
        #expect(ProcessArguments.parse([]) == nil)
        #expect(ProcessArguments.parse([0, 0, 0, 0, 65, 0]) == nil)
        #expect(ProcessArguments.parse([9, 0, 0, 0, 65, 0, 66, 0]) == ["B"], "un bloque cortado no se pasa del final")
    }

    @Test("Un proceso de verdad, y uno que no existe")
    func realProcess() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        process.environment = ["HIVE_CLAVE": "hunter2"]
        try process.run()
        defer { process.terminate() }
        #expect(ProcessArguments.read(process.processIdentifier) == ["/bin/sleep", "30"])
        #expect(ProcessArguments.read(-1) == nil)
        #expect(ProcessArguments.read(999_999) == nil)
    }

    @Test("Una Terminal con su nombre de fábrica dice qué corre; si la renombraste, manda tu nombre")
    func title() {
        var session = Session(name: "Terminal 3", kind: .shell)
        #expect(SessionTitle.shown(session, running: nil) == "Terminal 3")
        #expect(SessionTitle.shown(session, running: "npm run dev") == "npm run dev")
        session.name = "Servidor"
        #expect(SessionTitle.shown(session, running: "npm run dev") == "Servidor")
        session.name = "Terminal 3"
        session.autoNamed = false
        #expect(SessionTitle.shown(session, running: "npm run dev") == "Terminal 3")
    }
}
