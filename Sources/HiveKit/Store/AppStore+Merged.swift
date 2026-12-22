import Foundation
import HiveCore

/// Qué ramas ya están en la principal (ver `MergedBranches`).
extension AppStore {
    /// Lo lee en segundo plano. Se pide al abrir el Resumen de un proyecto y cada vez que cambia su git
    /// mientras lo mirás: con el Resumen cerrado no gasta nada. Si llega otro pedido en el medio, lo repite al terminar.
    func refreshMergedBranches(_ projectId: UUID) async {
        guard mergedReads[projectId] == nil else {
            mergedReads[projectId] = true
            return
        }
        defer { mergedReads[projectId] = nil }
        repeat {
            mergedReads[projectId] = false
            guard let project = project(projectId), let known = repositoryBranches[projectId] else { return }
            let gone = project.branches.filter { gitStatus(for: $0, in: project)?.upstreamGone == true }.map(\.name)
            let (git, previous) = (git, mergedBranches[projectId])
            let read = await Task.detached(priority: .utility) {
                MergedBranches.inspect(repo: project.path, branches: project.branches.map(\.name), known: known, gone: Set(gone),
                                       previous: previous, git: git)
            }.value
            if mergedBranches[projectId] != read { mergedBranches[projectId] = read }
        } while mergedReads[projectId] == true
    }
}
