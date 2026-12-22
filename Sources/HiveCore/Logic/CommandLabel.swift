import Foundation

/// La línea que se muestra de un comando que está corriendo, a partir de sus argumentos: «npm run dev» y no
/// «node /opt/homebrew/bin/npm run dev». Se corta en la primera opción y ante cualquier cosa que pueda ser
/// una clave: es para reconocerlo de un vistazo, no para repetir lo que escribiste.
public enum CommandLabel {
    private static let maxWords = 4
    private static let maxLength = 40

    /// nil si no hay nada que mostrar.
    public static func text(_ arguments: [String]) -> String? {
        var words = arguments.filter { !$0.isEmpty }
        // Node le pone su propio título al proceso, todo en el primer argumento: «npm run dev».
        if let title = words.first, title.contains(" "), !title.hasPrefix("/") {
            words = title.split(separator: " ").map(String.init) + words.dropFirst()
        }
        words = Array(words.drop { $0 == "env" || isAssignment($0) })
        // «-zsh»: el propio shell, por ejemplo un subshell o el momento antes de lanzar el programa.
        guard let first = words.first, !first.hasPrefix("-") else { return nil }
        var program = basename(first)
        var rest = words.dropFirst()
        if let interpreter = interpreter(program) {
            program = interpreter
            while let option = rest.first, option.hasPrefix("--"), option.count > 2 { rest = rest.dropFirst() }
            if let script = rest.first, !script.hasPrefix("-"), !script.contains(" ") {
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
                } else if let word = shown(script) {
                    program += " " + word
                } else {
                    return program
                }
            }
        }
        return line(program, Array(rest))
    }

    private static func line(_ program: String, _ rest: [String]) -> String? {
        var words = program.split(separator: " ").map(String.init)
        guard let name = words.first, !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        var rest = rest[...]
        if ["pass", "secret", "token", "vault"].contains(where: name.lowercased().contains) { rest = [] }
        // Las pocas opciones que dicen qué hace el comando.
        if let option = rest.first, telling[interpreter(name) ?? name]?.contains(option) == true {
            words.append(option)
            rest = rest.dropFirst()
        }
        for word in rest where !isAssignment(word) {
            guard words.count < maxWords, let word = shown(word) else { break }
            words.append(word)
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

    /// Un argumento tal como se muestra, o nil si hay que cortar ahí.
    private static func shown(_ word: String) -> String? {
        // De una URL, solo el servidor: el resto puede traer usuario, clave o un token.
        if word.contains("://") { return URLComponents(string: word)?.host }
        guard !word.hasPrefix("-"), !looksSecret(word), !word.contains(where: \.isWhitespace),
              !word.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return word.hasPrefix("/") || word.count > 24 ? basename(word) : word
    }

    private static func looksSecret(_ word: String) -> Bool {
        let lower = word.lowercased()
        // «usuario:clave@servidor»
        if let at = word.firstIndex(of: "@"), word[..<at].contains(":") { return true }
        if secretPrefixes.contains(where: lower.hasPrefix) { return true }
        let parts = lower.split { !$0.isLetter }.map(String.init)
        if parts.contains(where: secretWords.contains) || lower == "auth" { return true }
        // Larga y con letras y números mezclados: una clave, un hash.
        let plain = word.allSatisfy { $0.isLetter || $0.isNumber || "_-+=".contains($0) }
        return plain && word.count >= 16 && word.contains(where: \.isNumber) && word.contains(where: \.isLetter)
    }

    private static let secretWords: Set<String> = ["token", "secret", "password", "passwd", "pwd", "pass", "apikey", "credential", "credentials", "bearer"]
    private static let secretPrefixes = ["sk-", "sk_", "pk_", "rk_", "ghp_", "gho_", "ghs_", "github_pat_", "glpat-", "xox", "akia", "eyj", "aiza",
                                         "npm_", "hf_", "whsec_"]

    /// NOMBRE=valor
    private static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals > word.startIndex, let first = word.first, !first.isNumber else { return false }
        return word[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func basename(_ path: String) -> String { (path as NSString).lastPathComponent }
}
