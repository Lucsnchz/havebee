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
        (["npm", "install", "@types/node"], "npm install @types/node"),
        (["npm exec @angular/cli@17 new tienda"], "npm exec @angular/cli@17 new"),
        (["php", "artisan", "queue:work"], "php artisan queue:work"),
        (["tail", "-f", "storage/logs/laravel-2026-12-22.log"], "tail -f laravel-2026-12-22.log"),
        (["npx", "playwright", "test", "e2e/checkout-nuevo"], "npx playwright test e2e/checkout-nuevo"),
        (["rsync", "ana@servidor:/var/web", "."], "rsync ana@servidor:/var/web ."),
    ])
    func label(arguments: [String], expected: String) {
        #expect(CommandLabel.text(arguments) == expected)
    }

    @Test("Un programa instalado en una carpeta con espacios, como los de Herd", arguments: [
        (["php", "/Users/a/Library/Application Support/Herd/bin/composer", "install"], "composer install"),
        (["php", "/Users/a/Library/Application Support/Herd/bin/laravel", "new", "tienda"], "laravel new tienda"),
        (["node", "./Mis cosas/servidor.js", "local"], "node servidor.js local"),
        (["/bin/sh", "/Users/a/Mis cosas/subir todo.sh", "produccion"], "subir todo.sh produccion"),
        (["./Mis cosas/subir", "produccion"], "subir produccion"),
    ])
    func spaces(arguments: [String], expected: String) {
        #expect(CommandLabel.text(arguments) == expected)
    }

    @Test("Las opciones del intérprete no son el programa", arguments: [
        (["php", "-d", "memory_limit=-1", "artisan", "test"], "php artisan test"),
        (["php", "-d", "xdebug.mode=coverage", "vendor/bin/phpunit"], "phpunit"),
        (["php", "-dmemory_limit=-1", "artisan", "test"], "php artisan test"),
        (["php", "-d", "a=1", "-S", "localhost:8000"], "php -S localhost:8000"),
        (["python3", "-u", "worker.py"], "python worker.py"),
        (["python3", "-W", "ignore", "-X", "dev", "manage.py", "runserver"], "python manage.py runserver"),
        (["bash", "-x", "deploy.sh"], "deploy.sh"),
        (["bash", "-euo", "pipefail", "deploy.sh"], "deploy.sh"),
        (["node", "--max-old-space-size", "4096", "node_modules/.bin/vite", "build"], "vite build"),
        (["node", "--max-old-space-size=4096", "server.js"], "node server.js"),
        (["node", "--env-file", ".env", "server.js"], "node server.js"),
        (["node", "-r", "dotenv/config", "server.js"], "node server.js"),
        // Lo que traen es código, no un programa.
        (["php", "-r", "hunter2"], "php"),
        (["php", "-d", "a=1", "-r", "hunter2"], "php"),
        (["node", "--eval", "hunter2"], "node"),
        (["node", "-pe", "hunter2"], "node"),
        (["python3", "-uc", "hunter2"], "python"),
        (["zsh", "-lc", "hunter2"], "zsh"),
        (["bash", "-s", "hunter2"], "bash"),
        (["python3", "-", "hunter2"], "python"),
    ])
    func interpreterOptions(arguments: [String], expected: String) {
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
        // nombre:valor, y el nombre delata lo que sigue.
        (["python3.13", "/opt/homebrew/bin/http", "api.io", "X-Api-Key:9f8e7d6c5b"], "http api.io"),
        (["foo", "api_key:hunter2"], "foo"),
        (["http", "api.io", "Cookie:hunter2"], "http api.io"),
        (["foo", "clave:hunter2"], "foo"),
        (["foo", "apikey", "hunter2"], "foo"),
        (["redis-cli", "config", "requirepass", "hunter2"], "redis-cli config"),
        (["ngrok", "authtoken", "hunter2x"], "ngrok"),
        (["npm", "config", "set", "//registry.npmjs.org/:_authToken=npm_abcd1234"], "npm config set"),
        (["npm config set //registry.npmjs.org/:_authToken npm_abcd1234"], "npm config set"),
        (["npm run subir CLAVE=mi hunter2"], "npm run subir"),
        (["python3", "get_token.py", "hunter2"], "python get_token.py"),
        // Antes de la arroba.
        (["sqlplus", "scott/tiger"], "sqlplus"),
        (["sqlplus", "scott/tiger@orcl"], "sqlplus"),
        (["isql", "scott/tiger@orcl"], "isql"),
        (["isql", "scott,tiger@orcl"], "isql"),
        (["isql", "ana:1234/5@orcl"], "isql"),
        (["curl", "ana:hunt@er2@api.tienda.com"], "curl"),
        // Una URL sin «https://».
        (["curl", "api.io/v1?key=hunter2"], "curl"),
        (["curl", "api.io/v1/hunter2"], "curl api.io"),
        (["curl", "localhost:3000/aviso/hunter2"], "curl localhost:3000"),
        (["curl", "hooks.slack.com/services/T0AB12/B0CD34/xYzAbCdEfGh"], "curl hooks.slack.com"),
        // Claves largas: la barra es parte de la clave.
        (["foo", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"], "foo"),
        (["foo", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYZZQQWWEE"], "foo"),
        (["foo", "/K7MDENGbPxRfiCY/wJalrXUtnFEMI"], "foo"),
        (["foo", "SG.a1b2c3d4e5f6a7b8c9.x"], "foo"),
        (["foo", "ana:a8f5f167f44f4964e6c9"], "foo"),
        (["foo", "9f8e7d6c5b"], "foo"),
        // Lo que sigue a «login» o «unlock».
        (["node", "/opt/homebrew/bin/bw", "unlock", "hunter2"], "bw unlock"),
        (["foo", "login", "ana", "hunter2"], "foo login"),
        (["php", "artisan", "ana:login", "hunter2"], "php artisan ana:login"),
        (["node", "scripts/login.js", "hunter2"], "node scripts/login.js"),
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
