import HiveCore
import SwiftUI

/// Avisa si una IA va a preguntar si confiás en la carpeta antes de empezar (ver `FolderTrust`): sola, se quedaría ahí.
struct FolderTrustNotice: View {
    struct Pair: Hashable {
        let kind: SessionKind
        let project: UUID
    }

    @Environment(AppStore.self) private var store
    /// Las que van a preguntar (ver `findsUntrusted`).
    let pairs: [Pair]
    /// Con varias tareas a la vista, en cuál proyecto.
    var namesProject = false

    var body: some View {
        Label(Self.text(pairs.map { pair in
            let name = namesProject ? store.project(pair.project)?.name : nil
            return name.map { String(localized: "\(pair.kind.defaultName) en \($0)") } ?? pair.kind.defaultName
        }), systemImage: "exclamationmark.triangle")
            .font(HiveFont.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func text(_ names: [String]) -> String {
        let list = names.formatted(.list(type: .and))
        return names.count == 1
            ? String(localized: "\(list) todavía no sabe si confiás en la carpeta. Lo pregunta al abrirse y no empieza hasta que contestes: abrí antes una sesión ahí y contestale.")
            : String(localized: "\(list) todavía no saben si confiás en la carpeta. Lo preguntan al abrirse y no empiezan hasta que contestes: abrí antes una sesión de cada una ahí y contestales.")
    }

    /// Las que van a abrirse para hacer esto: la que trabaja y, si el proyecto lo pide, la que la revisa.
    @MainActor static func pairs(_ errands: [Errand], store: AppStore) -> [Pair] {
        var pairs: [Pair] = []
        for errand in errands {
            let reviewer = store.project(errand.projectId)?.reviews == true ? store.reviewer(of: errand.kind) : nil
            for kind in [errand.kind, reviewer].compactMap(\.self) {
                let pair = Pair(kind: kind, project: errand.projectId)
                if !pairs.contains(pair) { pairs.append(pair) }
            }
        }
        return pairs
    }
}

extension View {
    /// Busca cuáles de `pairs` van a preguntar. Va en la vista de afuera: el aviso todavía no está en la pantalla.
    func findsUntrusted(_ pairs: [FolderTrustNotice.Pair], store: AppStore, into result: Binding<[FolderTrustNotice.Pair]>) -> some View {
        task(id: pairs) {
            let agents = store.environment.agents, home = store.environment.home
            let places = pairs.compactMap { pair in store.project(pair.project).map { (pair, $0.path) } }
            let found = await Task.detached(priority: .userInitiated) {
                places.filter { FolderTrust.isPending($0.0.kind, in: $0.1, agents: agents, home: home) }.map(\.0)
            }.value
            if !Task.isCancelled, result.wrappedValue != found { result.wrappedValue = found }
        }
    }
}
