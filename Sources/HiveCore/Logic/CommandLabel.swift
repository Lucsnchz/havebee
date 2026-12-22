import Foundation

/// La línea que se muestra de un comando que está corriendo, a partir de sus argumentos: «npm run dev» y no
/// «node /opt/homebrew/bin/npm run dev». Se corta en la primera opción y ante cualquier cosa que pueda ser
/// una clave: es para reconocerlo de un vistazo, no para repetir lo que escribiste. Ante la duda, de menos.
public enum CommandLabel {
    private static let maxWords = 4
    private static let maxLength = 40

    /// nil si no hay nada que mostrar.
    public static func text(_ arguments: [String]) -> String? {
        var words = arguments.filter { !$0.isEmpty }
        // Node le pone su propio título al proceso, todo en el primer argumento: «npm run dev». Ahí no se
        // sabe dónde termina un valor con espacios, así que NOMBRE=valor corta.
        if let title = words.first, title.contains(" "), !title.hasPrefix("/") {
            words = Array((title.split(separator: " ").map(String.init) + words.dropFirst()).prefix { !isAssignment($0) })
        }
        words = Array(words.drop { $0 == "env" || isAssignment($0) })
        // «-zsh»: el propio shell, por ejemplo un subshell o el momento antes de lanzar el programa.
        guard let first = words.first, !first.hasPrefix("-") else { return nil }
        var program = basename(first)
        var rest = words.dropFirst()
        if let interpreter = interpreter(program) {
            program = interpreter
            while let option = rest.first, option.hasPrefix("--"), option.count > 2 { rest = rest.dropFirst() }
            if let script = rest.first, !script.hasPrefix("-"), !script.contains("://"), !script.contains(" ") {
                rest = rest.dropFirst()
                let name = basename(script)
                let hasExtension = !(name as NSString).pathExtension.isEmpty
                if script.contains("/"), !hasExtension {
                    // Un programa escrito en ese lenguaje: npm, composer, pint, vite.
                    program = name
                } else if hasExtension, script.split(separator: "/").dropLast().last == "bin" {
                    program = (name as NSString).deletingPathExtension
                } else if shells.contains(interpreter) {
                    program = name
                } else if !looksLikeKey(script), script.allSatisfy(isPlain) {
                    program += " " + short(script)
                } else {
                    return program
                }
            }
        }
        return line(program, Array(rest))
    }

    private static func line(_ program: String, _ rest: [String]) -> String? {
        var words = program.split(separator: " ").map(String.init)
        guard let name = words.first, !program.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        var rest = announcesSecret(program) ? [] : rest[...]
        // Las pocas opciones que dicen qué hace el comando.
        if let option = rest.first, telling[interpreter(name) ?? name]?.contains(option) == true {
            words.append(option)
            rest = rest.dropFirst()
        }
        for word in rest where !isAssignment(word) {
            guard words.count < maxWords, let text = shown(word) else { break }
            words.append(text)
            if announcesSecret(word) { break }
        }
        while words.count > 1, words.joined(separator: " ").count > maxLength { words.removeLast() }
        return String(words.joined(separator: " ").prefix(maxLength))
    }

    private static let telling: [String: Set<String>] = ["tail": ["-f", "-F"], "python": ["-m"], "php": ["-S"]]
    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish"]
    private static let languages: Set<String> = ["node", "php", "python", "ruby", "perl", "bun", "deno"]

    /// «php8.4», «python3» y «Python» son php y python; nil si no corre programas de otros.
    private static func interpreter(_ program: String) -> String? {
        var name = program.lowercased()
        while let last = name.last, last.isNumber || last == "." { name.removeLast() }
        return shells.contains(name) || languages.contains(name) ? name : nil
    }

    // MARK: - Claves

    /// Un argumento tal como se muestra, o nil si hay que cortar ahí.
    private static func shown(_ word: String) -> String? {
        // De una URL, solo el servidor: el resto puede traer usuario, clave o un token.
        if word.contains("://") { return URLComponents(string: word)?.host.flatMap { $0.isEmpty ? nil : $0 } }
        guard !word.hasPrefix("-"), word.allSatisfy(isPlain) else { return nil }
        let word = server(word) ?? word
        return looksSecret(word) ? nil : short(word)
    }

    /// De una ruta larga, el archivo.
    private static func short(_ word: String) -> String { word.hasPrefix("/") || word.count > 24 ? basename(word) : word }

    /// Los demás («?», «=», «&», «%», «$»…) son de una consulta, de una clave o de código.
    private static func isPlain(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || "._-/:@+~^,".contains(character)
    }

    /// El servidor de una URL escrita sin «https://»: «api.io/v1», «localhost:3000/aviso».
    private static func server(_ word: String) -> String? {
        guard !word.contains("@") else { return nil }
        return word.range(of: #"^[\w-]+(\.[\w-]+)+(:\d+)?(?=/)|^[\w-]+:\d+(?=/)"#, options: .regularExpression).map { String(word[$0]) }
    }

    private static func looksSecret(_ word: String) -> Bool {
        // «usuario:clave@servidor», «usuario/clave@servidor». En «@angular/cli@17» la barra es del nombre.
        if let at = word.lastIndex(of: "@"), word[..<at].contains(where: { $0 == ":" || $0 == "," || ($0 == "/" && word.first != "@") }) {
            return true
        }
        let lower = word.lowercased()
        return secretNames.contains(where: lower.contains) || looksLikeKey(word)
            || lower.split(whereSeparator: ":/@,".contains).contains { part in secretPrefixes.contains(where: part.hasPrefix) }
    }

    /// Larga y con letras y números, o con las dos cosas intercaladas («9f8e7d6c5b»): una clave, un hash.
    private static func looksLikeKey(_ word: String) -> Bool {
        // Una clave puede traer «/», así que cuenta como parte. Con un punto, o con «-» además de «/», es un
        // archivo y se mira cada palabra por separado: «logs/laravel-2026-12-22.log» no es una clave.
        let isFile = word.contains(".") || (word.contains("/") && word.contains { "-_".contains($0) })
        return word.split(whereSeparator: (isFile ? ":@,~^./-_+" : ":@,~^").contains).contains { part in
            let digits: [Bool] = part.compactMap { $0.isNumber ? true : $0.isLetter ? false : nil }
            let changes = zip(digits, digits.dropFirst()).filter { $0 != $1 }.count
            return changes >= 4 || (changes > 0 && part.count >= 16)
        }
    }

    /// Lo que sigue puede ser una clave.
    private static func announcesSecret(_ text: String) -> Bool {
        let lower = text.lowercased()
        return secretNames.contains(where: lower.contains) || secretCommands.contains(where: lower.contains)
    }

    /// Se buscan también dentro de otra palabra: «X-Api-Key», «_authToken», «requirepass».
    private static let secretNames = ["key", "token", "auth", "secret", "pass", "pwd", "clave", "contraseña", "credential", "bearer", "cookie"]
    private static let secretCommands = ["login", "signin", "unlock", "vault", "sqlplus"]
    private static let secretPrefixes = ["sk-", "sk_", "pk_", "rk_", "ghp_", "gho_", "ghs_", "github_pat_", "glpat-", "xox", "akia", "eyj", "aiza",
                                         "npm_", "hf_", "whsec_"]

    /// NOMBRE=valor
    private static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals > word.startIndex, let first = word.first, !first.isNumber else { return false }
        return word[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func basename(_ path: String) -> String { (path as NSString).lastPathComponent }
}
