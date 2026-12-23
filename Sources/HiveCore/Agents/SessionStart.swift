import Foundation

/// Con qué arranca una sesión nueva: tu pedido y lo que elegiste del agente. Lo que está en nil va como
/// siempre, con lo que ya tenés configurado en ese agente.
public struct SessionStart: Codable, Hashable, Sendable {
    public var prompt: String?
    public var model: String?
    public var effort: String?
    public var permissions: AgentPermissions?
    /// El pedido ya salió en un lanzamiento y falta que el agente confirme que lo recibió. No se manda
    /// dos veces: si no lo confirma, queda como borrador para que decidas vos.
    public var promptSent: Bool?
    /// La sesión sobre la que se pide una segunda opinión: recibe un resumen de esa charla, que no se toca.
    public var secondOpinionOf: UUID?
    /// Llegó de otra computadora y acá todavía no trabajó. Su conversación trae los permisos que tenía allá y el
    /// agente los recupera al retomarla: hasta su primer turno acá, los de acá van escritos en cada lanzamiento.
    public var arrived: Bool?
    /// Es una revisión que abrió Havebee (ver `Review`), no una segunda opinión que pediste vos.
    public var isReview: Bool?

    /// Es una segunda opinión, pero no se sabe sobre cuál: sigue en solo lectura, sin el resumen de la otra charla.
    public static let unknownOriginal = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    /// Todo viaja como argumentos del proceso, y macOS les pone un máximo (junto con el entorno).
    public static let maxPromptBytes = 200_000

    public init(prompt: String? = nil, model: String? = nil, effort: String? = nil, permissions: AgentPermissions? = nil,
                secondOpinionOf: UUID? = nil) {
        self.prompt = prompt
        self.model = model
        self.effort = effort
        self.permissions = permissions
        self.secondOpinionOf = secondOpinionOf
    }

    /// Nada de lo que venga mal puede dar por dañado el estado entero.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        prompt = try? c.decodeIfPresent(String.self, forKey: .prompt)
        model = try? c.decodeIfPresent(String.self, forKey: .model)
        effort = try? c.decodeIfPresent(String.self, forKey: .effort)
        // Un permiso que esta versión no conoce: ante la duda, el que no toca nada.
        permissions = (try? c.decodeIfPresent(String.self, forKey: .permissions)).map { AgentPermissions(rawValue: $0) ?? .readOnly }
        promptSent = try? c.decodeIfPresent(Bool.self, forKey: .promptSent)
        arrived = try? c.decodeIfPresent(Bool.self, forKey: .arrived)
        isReview = try? c.decodeIfPresent(Bool.self, forKey: .isReview)
        // Si viene rota sigue siendo una segunda opinión: si no, ganaría permisos.
        secondOpinionOf = c.contains(.secondOpinionOf) ? (try? c.decode(UUID.self, forKey: .secondOpinionOf)) ?? Self.unknownOriginal : nil
    }

    /// Lo escrito en una hoja, listo para guardar: sin espacios de más ni caracteres que no pueden ir en un
    /// argumento. Nil si no quedó nada: arranca como siempre.
    public var cleaned: SessionStart? {
        var result = self
        result.prompt = prompt.flatMap(Self.cleanPrompt)
        result.model = model.flatMap(Self.cleanName)
        result.effort = effort.flatMap(Self.cleanName)
        return result == SessionStart() ? nil : result
    }

    public var isPromptTooLong: Bool { (prompt?.utf8.count ?? 0) > Self.maxPromptBytes }

    /// El pedido que todavía no salió.
    public var pendingPrompt: String? { promptSent == true ? nil : prompt }

    /// Lo que sigue valiendo si la conversación pasa a otra IA: los modelos y esfuerzos son de cada una.
    public func moving(to kind: SessionKind) -> SessionStart? {
        let offered = AgentPermissions.offered(by: kind)
        let start = SessionStart(prompt: pendingPrompt, permissions: permissions.map { offered.contains($0) ? $0 : .readOnly },
                                 secondOpinionOf: secondOpinionOf)
        return start == SessionStart() ? nil : start
    }

    /// Con qué arranca una sesión que llega de otra computadora. Un paquete se puede armar a mano: de lo que trae
    /// se toma solo lo que restringe, y lo demás queda como estaba acá. El pedido de acá tampoco sigue: queda como
    /// borrador (ver `Session.keepPromptAsDraft`). De qué charla opina no se le cree (elegiría cuál
    /// leer): alcanza con que siga en solo lectura.
    public static func restricting(_ mine: SessionStart?, with theirs: SessionStart?) -> SessionStart? {
        var start = mine ?? SessionStart()
        start.prompt = nil
        start.promptSent = nil
        if theirs?.secondOpinionOf != nil, start.secondOpinionOf == nil { start.secondOpinionOf = unknownOriginal }
        if start.secondOpinionOf != nil || theirs?.permissions == .readOnly {
            start.permissions = .readOnly
        } else if theirs?.permissions == .ask, start.permissions != .readOnly {
            start.permissions = .ask
        }
        return start == SessionStart() ? nil : start
    }

    /// Una sesión que se instala acá: con lo que dice `restricting` y sin los permisos que traiga su conversación.
    public static func arriving(_ mine: SessionStart?, with theirs: SessionStart?, kind: SessionKind) -> SessionStart? {
        let start = restricting(mine, with: theirs)
        guard kind.takesPrompt else { return start }
        var arrived = start ?? SessionStart()
        arrived.arrived = true
        return arrived
    }

    /// Las opciones, como argumentos de `kind`. Van solo al empezar la conversación: al retomarla, cada
    /// agente vuelve con las suyas, también con lo que hayas cambiado adentro (ver `resumeOptions`).
    public func options(for kind: SessionKind) -> [String] {
        guard kind.takesPrompt else { return [] }
        var args: [String] = []
        if let model { args += ["--model", model] }
        if let effort {
            switch kind {
            case .codex: args += ["-c", "model_reasoning_effort=" + TOML.string(effort)]
            case .grok: args += ["--reasoning-effort", effort]
            default: args += ["--effort", effort]
            }
        }
        // Una segunda opinión va en solo lectura, diga lo que diga lo guardado.
        if let permissions = secondOpinionOf == nil ? permissions : .readOnly { args += permissions.arguments(for: kind) }
        return args + unattended(for: kind)
    }

    /// Qué quieren decir los permisos elegidos, debajo del selector.
    public func explanation(for kind: SessionKind) -> String? {
        // Ver `EventBridge.readOnly`.
        if kind == .claude, secondOpinionOf != nil { return String(localized: "No puede editar archivos. Para correr un comando que no sea de lectura te pide permiso.") }
        return permissions?.explanation(for: kind)
    }

    /// Lo que hay que repetir al retomar: Claude vuelve con su modelo, pero no con el esfuerzo. Con los permisos
    /// vuelve salvo que preguntara antes de cada cambio: ahí les gana el `defaultMode` de sus ajustes, si hay uno.
    /// Una segunda opinión vuelve siempre en solo lectura, con cualquiera: en otra computadora, lo que el agente
    /// tenga guardado o configurado puede ser otra cosa. Una que recién llegó va con los permisos de acá y, si no se
    /// eligieron, con los que preguntan antes de cada cambio.
    public func resumeOptions(for kind: SessionKind) -> [String] {
        guard kind.takesPrompt else { return [] }
        let isClaude = kind == .claude
        let effort = isClaude ? effort.map { ["--effort", $0] } ?? [] : []
        if arrived == true {
            let permissions = secondOpinionOf == nil ? permissions ?? .asking(for: kind) : .readOnly
            return effort + permissions.arguments(replacingSavedFor: kind)
        }
        let repeated = secondOpinionOf != nil ? AgentPermissions.readOnly : isClaude && permissions == .ask ? .ask : nil
        return effort + (repeated?.arguments(for: kind) ?? []) + unattended(for: kind)
    }

    /// La que revisa sola no tiene a quién preguntarle, y nadie más le puede abrir la puerta: lo que su solo lectura no
    /// permite, no lo hace. (Codex podría tener configurado quien apruebe por vos.)
    private func unattended(for kind: SessionKind) -> [String] {
        isReview == true && kind == .codex ? ["--ask-for-approval", "never"] : []
    }

    /// El pedido como los últimos argumentos. El `--` va siempre: sin él, uno que empieza con un guion
    /// sería una opción y una sola palabra («review») podría ser un subcomando.
    public static func arguments(prompt: String, for kind: SessionKind) -> [String] {
        // Claude busca subcomandos («doctor», «mcp») también después del `--`, pero solo si son exactos.
        let isWord = !prompt.contains(where: \.isWhitespace)
        return ["--", kind == .claude && isWord ? prompt + " " : prompt]
    }

    private static func cleanPrompt(_ text: String) -> String? {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let visible = String(String.UnicodeScalarView(lines.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        return visible.isEmpty ? nil : visible
    }

    /// Un modelo o un esfuerzo escrito a mano: con un guion adelante el agente lo tomaría como otra opción.
    private static func cleanName(_ text: String) -> String? {
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "-" })
        return name.isEmpty ? nil : name
    }
}

extension SessionKind {
    /// Se le puede pasar un pedido y sus opciones al lanzarlo.
    public var takesPrompt: Bool {
        switch self {
        case .claude, .codex, .grok: true
        case .gemini, .shell: false
        }
    }
}

extension Session {
    /// A qué IA se le puede pedir una segunda opinión: a la otra, si ya hay una charla y vive en esta computadora.
    public var secondOpinionAgents: [SessionKind] {
        guard kind.reportsConversation, lastActivityAt != nil, elsewhere == nil, sentAway == nil else { return [] }
        return [.codex, .claude].filter { $0 != kind }
    }

    /// Si su nombre salió de un pedido que el agente no recibió: es el comienzo de ese texto.
    var isNamedAfterDraft: Bool {
        [recoveredDraft, start?.prompt].compactMap(\.self).flatMap { $0.split(whereSeparator: \.isNewline) }
            .contains { SessionTitle.from(prompt: String($0)) == name }
    }

    /// El agente ya tiene el pedido con el que arrancó: no hace falta guardarlo.
    public mutating func promptArrived() {
        guard start?.promptSent == true else { return }
        start?.prompt = nil
        start?.promptSent = nil
        if start == SessionStart() { start = nil }
    }

    /// Ya trabajó en esta computadora: su conversación quedó con los permisos de acá.
    public mutating func workedHere() {
        guard start?.arrived == true else { return }
        start?.arrived = nil
        if start == SessionStart() { start = nil }
    }

    /// Se cortó sin confirmar que recibió el pedido: queda como borrador, a la vista, sin volver a mandarlo.
    public mutating func recoverUnconfirmedPrompt() {
        if start?.promptSent == true { keepPromptAsDraft() }
    }

    /// La sesión sigue en otra computadora: el pedido que no salió queda acá como borrador. Si la sesión vuelve, la
    /// charla ya siguió con otra cosa y mandarlo solo haría algo que quizás ya no querés.
    public mutating func keepPromptAsDraft() {
        guard let prompt = start?.prompt else { return }
        keepDraft(prompt)
        start?.promptSent = true
        promptArrived()
    }

    /// Suma un borrador al que ya había, sin repetirlo: Codex a veces devuelve el mismo pedido.
    public mutating func keepDraft(_ draft: String) {
        // De a párrafos enteros: un «no» suelto no es parte de «Anotá los cambios».
        func includes(_ text: String, _ other: String) -> Bool { "\n\n\(text)\n\n".contains("\n\n\(other)\n\n") }
        guard let saved = recoveredDraft, !includes(draft, saved) else {
            recoveredDraft = draft
            return
        }
        if !includes(saved, draft) { recoveredDraft = saved + "\n\n" + draft }
    }
}

/// Cuánto puede hacer un agente sin preguntarte. No está la opción de saltear todos los permisos.
public enum AgentPermissions: String, Codable, CaseIterable, Sendable {
    case ask, edits, auto, readOnly

    /// Los que tiene Claude ahora, según el `permission_mode` de sus hooks. Nil si no lo dice, si es otro modo o
    /// si habla un subagente, que puede tener los suyos.
    public init?(claudePayload payload: JSONValue) {
        guard (payload["agent_id"]?.string ?? "").isEmpty else { return nil }
        switch payload["permission_mode"]?.string {
        case "default": self = .ask
        case "acceptEdits": self = .edits
        case "auto": self = .auto
        case "plan": self = .readOnly
        default: return nil
        }
    }

    /// Codex no tiene un modo que pregunte antes de cada cambio aparte de «Solo lectura».
    public static func offered(by kind: SessionKind) -> [AgentPermissions] {
        switch kind {
        case .claude, .grok: allCases
        case .codex: [.edits, .auto, .readOnly]
        case .gemini, .shell: []
        }
    }

    /// El que pregunta antes de cada cambio en ese agente.
    public static func asking(for kind: SessionKind) -> AgentPermissions { offered(by: kind).contains(.ask) ? .ask : .readOnly }

    public func label(for kind: SessionKind) -> String {
        switch self {
        case .ask: String(localized: "Preguntar antes de cada cambio")
        case .edits: kind == .codex ? String(localized: "Editar en la carpeta") : String(localized: "Editar sin preguntar")
        case .auto: String(localized: "Automático")
        case .readOnly: kind == .codex ? String(localized: "Solo lectura") : String(localized: "Planificar primero")
        }
    }

    func explanation(for kind: SessionKind) -> String {
        switch self {
        case .ask: String(localized: "Lee el proyecto. Te pide permiso para cambiar archivos o correr comandos.")
        case .edits: kind == .codex ? String(localized: "Cambia archivos y corre comandos en la carpeta. Para salir de ahí te pregunta.")
            : String(localized: "Cambia, mueve y borra archivos de la carpeta sin pedirte permiso. Para otros comandos te pregunta.")
        case .auto: String(localized: "Una revisión automática contesta los permisos por vos.")
        case .readOnly: kind == .codex ? String(localized: "Lee el proyecto. No puede cambiar archivos sin que se lo permitas.")
            : String(localized: "Lee el proyecto y te muestra un plan. No edita archivos hasta que lo apruebes, pero puede correr comandos.")
        }
    }

    func arguments(for kind: SessionKind) -> [String] {
        switch (kind, self) {
        case (.codex, .edits): ["--sandbox", "workspace-write", "--ask-for-approval", "on-request"]
        case (.codex, .auto): ["--approve-for-me"]
        case (.codex, _): ["--sandbox", "read-only"]
        case (.claude, .ask): ["--permission-mode", "manual"]
        case (.grok, .ask): ["--permission-mode", "default"]
        case (_, .edits): ["--permission-mode", "acceptEdits"]
        case (_, .auto): ["--permission-mode", "auto"]
        case (_, .readOnly): ["--permission-mode", "plan"]
        case (_, .ask): []
        }
    }

    /// Para que no quede ninguno de los que guardó la conversación. Codex guarda por separado el sandbox, si
    /// pregunta, quién contesta y en qué otras carpetas escribe: vuelve con cada uno que no se le diga.
    func arguments(replacingSavedFor kind: SessionKind) -> [String] {
        var args = arguments(for: kind)
        guard kind == .codex, self != .auto else { return args } // «--approve-for-me» ya los fija todos
        if !args.contains("--ask-for-approval") { args += ["--ask-for-approval", "on-request"] }
        return args + ["-c", #"approvals_reviewer="user""#, "-c", "sandbox_workspace_write.writable_roots=[]"]
    }
}
