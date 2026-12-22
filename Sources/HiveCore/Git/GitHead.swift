import Foundation

/// En qué rama está una carpeta, según git.
public enum GitHead: Equatable, Sendable {
    case branch(String)
    /// Un commit suelto, o una carpeta que ya no existe o no es de git.
    case none
    /// git no pudo contestar: no dice nada de la carpeta.
    case failed(GitProblem)

    public var branch: String? { if case .branch(let name) = self { name } else { nil } }
    public var problem: GitProblem? { if case .failed(let problem) = self { problem } else { nil } }
}

/// Por qué git no pudo contestar.
public struct GitProblem: Error, Hashable, Sendable {
    /// Lo que dijo git (o macOS, si ni siquiera lo dejó arrancar).
    public let message: String
    /// El comando que lo arregla, cuando se sabe.
    public let fix: String?

    public init(message: String) {
        self.message = message
        // Después de actualizar Xcode, macOS frena git hasta que aceptes la licencia.
        fix = message.localizedCaseInsensitiveContains("xcode license") ? "sudo xcodebuild -license accept" : nil
    }

    /// nil si el resultado sí es una respuesta: salió bien, HEAD no apunta a una rama (código 1, sin
    /// errores) o la carpeta no es un repo.
    init?(_ result: CommandResult) {
        guard !result.ok, !result.stderr.contains("not a git repository") else { return nil }
        let errors = result.stderr.split(separator: "\n").filter { !$0.hasPrefix("warning:") }
        if result.status == 1 && errors.isEmpty { return nil }
        self.init(message: result.errorMessage.isEmpty ? String(localized: "git terminó con el código \(result.status).") : result.errorMessage)
    }
}
