import Foundation

/// Un modelo que ofrece un agente.
public struct AgentModel: Hashable, Sendable, Identifiable {
    /// Lo que se le pasa al agente.
    public let id: String
    public let name: String
    /// Los esfuerzos que admite, de menor a mayor.
    public let efforts: [String]

    public init(id: String, name: String, efforts: [String]) {
        self.id = id
        self.name = name
        self.efforts = efforts
    }
}

/// Los modelos y esfuerzos para elegir al crear una sesión. Codex y Grok guardan su lista en disco cada vez
/// que la actualizan; en Claude van los nombres cortos, que siempre apuntan a la última versión de cada uno.
/// Es una ayuda para no escribirlos: si falta uno, se puede poner a mano.
public enum AgentCatalog {
    private static let effortOrder = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    /// Lee del disco: fuera del hilo principal.
    public static func models(for kind: SessionKind, agents: AgentStorage) -> [AgentModel] {
        switch kind {
        case .claude:
            [("fable", "Fable"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")].map {
                AgentModel(id: $0.0, name: $0.1, efforts: ["low", "medium", "high", "xhigh", "max"])
            }
        case .codex: codexModels(read(agents.codexHome))
        case .grok: grokModels(read(agents.grokHome))
        case .gemini, .shell: []
        }
    }

    /// Los esfuerzos de `model` o, si va el de siempre (no se sabe cuál es) o uno escrito a mano, los de todos.
    public static func efforts(of model: String?, in models: [AgentModel]) -> [String] {
        if let known = models.first(where: { $0.id == model }) { return known.efforts }
        return sorted(models.flatMap(\.efforts))
    }

    public static func effortLabel(_ effort: String) -> String {
        switch effort {
        case "none": String(localized: "Ninguno")
        case "minimal": String(localized: "Mínimo")
        case "low": String(localized: "Bajo")
        case "medium": String(localized: "Medio")
        case "high": String(localized: "Alto")
        case "xhigh": String(localized: "Muy alto")
        case "max": String(localized: "Máximo")
        default: effort
        }
    }

    private static func read(_ home: URL) -> JSONValue? {
        (try? Data(contentsOf: home.appendingPathComponent("models_cache.json"))).flatMap(JSONValue.parse)
    }

    /// `{"models": [{"slug", "display_name", "visibility", "priority", "supported_reasoning_levels": [{"effort"}]}]}`
    static func codexModels(_ cache: JSONValue?) -> [AgentModel] {
        guard case .array(let items)? = cache?["models"] else { return [] }
        return items.filter { $0["visibility"]?.string != "hide" }
            .sorted { ($0["priority"]?.asDouble ?? .infinity) < ($1["priority"]?.asDouble ?? .infinity) }
            .compactMap { item in
                guard let id = item["slug"]?.string, !id.isEmpty else { return nil }
                return AgentModel(id: id, name: item["display_name"]?.string ?? id,
                                  efforts: efforts(item["supported_reasoning_levels"], key: "effort"))
            }
    }

    /// `{"models": {"<id>": {"info": {"name", "hidden", "reasoning_efforts": [{"value"}]}}}}`
    static func grokModels(_ cache: JSONValue?) -> [AgentModel] {
        guard case .object(let items)? = cache?["models"] else { return [] }
        return items.filter { $0.value["info"]?["hidden"]?.asBool != true }
            .map { id, item in
                AgentModel(id: id, name: item["info"]?["name"]?.string ?? id,
                           efforts: efforts(item["info"]?["reasoning_efforts"], key: "value"))
            }
            // Vienen sin orden: primero las versiones más nuevas.
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
    }

    private static func efforts(_ value: JSONValue?, key: String) -> [String] {
        guard case .array(let items)? = value else { return [] }
        return sorted(items.compactMap { $0[key]?.string })
    }

    /// Sin repetir, de menor a mayor; los que no conocemos, al final.
    private static func sorted(_ efforts: [String]) -> [String] {
        var seen = Set<String>()
        let unique = efforts.filter { seen.insert($0).inserted }
        return effortOrder.filter(unique.contains) + unique.filter { !effortOrder.contains($0) }
    }
}
