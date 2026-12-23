import Foundation
import HiveCore

/// Alerta con una acción opcional (ej. "Borrar igual").
public struct AppAlert: Identifiable {
    public let id = UUID()
    public var title: String
    public var message: String
    public var actionTitle: String?
    public var action: (() -> Void)?
    /// La acción borra o corta algo («Borrar igual», «Archivar igual»): el botón va en rojo.
    public var isDestructive: Bool
    /// Botón que cierra sin hacer nada (por defecto «Cancelar» si hay acción, «OK» si no).
    public var cancelTitle: String?

    public init(title: String, message: String, actionTitle: String? = nil, isDestructive: Bool = false,
                cancelTitle: String? = nil, action: (() -> Void)? = nil) {
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.isDestructive = isDestructive
        self.cancelTitle = cancelTitle
        self.action = action
    }
}

/// Algo que se puede deshacer por unos segundos: la cápsula de abajo al centro y ⌘Z. Sin `undo`
/// es solo un aviso corto en la misma cápsula («Copié .env y auth.json a «feature-x»»).
public struct UndoAction: Identifiable {
    public let id = UUID()
    /// Por ejemplo: Archivaste «Claude 2».
    public let message: String
    public let expiresAt: Date
    let undo: (() -> Void)?

    /// Si ofrece «Deshacer» o es solo un aviso.
    public var canUndo: Bool { undo != nil }
}

/// La rama que tenía la carpeta principal cuando elegiste «Dejar así».
struct KeptHead: Equatable {
    let projectId: UUID
    let head: String

    /// Si lo que elegiste vale también con la carpeta en `current` ("" si está en un commit suelto, que
    /// suele ser de paso: al volver a la misma rama no es otro cambio).
    func covers(_ current: String?) -> Bool { current == head || current == "" }
}

/// Qué hacer después de un checkout que se pidió para abrir algo.
public enum AfterCheckout: Equatable {
    case createSession(SessionKind, SessionStart? = nil)
    case openSession(UUID)
    case nothing
}

public struct PendingCheckout: Identifiable {
    public let id = UUID()
    public let branchId: UUID
    public let branchName: String
    public let currentHead: String
    public let after: AfterCheckout
    /// Sesiones abiertas en otras ramas de la carpeta principal (van a ver el cambio).
    public let runningElsewhere: Int
    /// Hay cambios sin commitear en la carpeta principal.
    public let dirty: Bool

    /// Dónde quedó el pedido de la sesión que se iba a crear, si el checkout no se hace.
    var heldPromptNote: String? {
        guard case .createSession(_, let start?) = after, start.prompt != nil else { return nil }
        return start.secondOpinionOf == nil ? String(localized: "Guardé tu pedido: está en «Nueva sesión con un pedido…» de «\(branchName)»")
            : String(localized: "Guardé tu pedido: vuelve cuando pidas otra vez la segunda opinión")
    }

    /// Texto del diálogo de confirmación.
    public var message: String {
        let head = currentHead.isEmpty ? String(localized: "un commit suelto (HEAD desacoplado)") : NameList.quoted(currentHead)
        var text = String(localized: "La carpeta principal está en \(head). Esta rama no tiene worktree, así que para trabajar en ella hay que cambiar la carpeta principal.")
        if dirty {
            text += "\n\n" + String(localized: "Hay cambios sin commitear: git los lleva a la nueva rama, o cancela el checkout si chocan.")
        }
        if runningElsewhere > 0 {
            text += "\n\n"
            text += runningElsewhere == 1 ? String(localized: "Una sesión abierta en otra rama de la carpeta principal va a quedar viendo esta rama.")
                : String(localized: "\(runningElsewhere) sesiones abiertas en otras ramas de la carpeta principal van a quedar viendo esta rama.")
        }
        return text
    }
}

public struct PendingRemoval: Identifiable {
    public let id = UUID()
    public let item: SidebarItem
    public let title: String
    public let message: String
    public let isWorktree: Bool
    /// Una sesión que todavía no está archivada: el diálogo ofrece archivarla en lugar de eliminarla.
    public var offersArchive = false
}

public struct RenameRequest: Identifiable {
    public let id = UUID()
    public let item: SidebarItem
}

public struct NewBranchTarget: Identifiable {
    public let id: UUID // proyecto
    public var initialBranch: String? = nil
}

/// «Nueva sesión con un pedido…»: en qué rama y con qué empieza la hoja.
public struct NewSessionTarget: Identifiable {
    public let id = UUID()
    public let branchId: UUID
    public var kind: SessionKind
    public var start = SessionStart()
}

public struct CustomizeTarget: Identifiable {
    public let id: UUID // proyecto
}

public struct MCPEditorTarget: Identifiable {
    public let id = UUID()
    public let projectId: UUID
    /// nil para uno nuevo.
    public let serverName: String?
}

public struct CommandEditorTarget: Identifiable {
    public let id = UUID()
    public let projectId: UUID
    public let commandId: UUID?
}

/// Archivos para el visor de diffs y cuál está abierto.
public struct DiffTarget: Identifiable {
    public struct File: Hashable, Sendable {
        public let change: GitChange
        public let staged: Bool
    }

    public let id = UUID()
    public let directory: String
    public let files: [File]
    public var selected: Int
    /// Muestra todo lo que cambió desde ese commit, no solo lo que falta guardar en uno.
    var base: String?

    static func make(directory: String, changes: BranchChanges) -> DiffTarget {
        DiffTarget(directory: directory, files: changes.changes.map { File(change: $0, staged: false) }, selected: 0, base: changes.base)
    }

    /// Preparados primero y después los cambios, como en la lista; abre en `change`.
    public static func make(directory: String, status: GitStatus, change: GitChange, staged: Bool) -> DiffTarget {
        let files = status.changes.filter(\.isStaged).map { File(change: $0, staged: true) }
            + status.changes.filter(\.isUnstaged).map { File(change: $0, staged: false) }
        let index = files.firstIndex(of: File(change: change, staged: staged)) ?? 0
        return DiffTarget(directory: directory, files: files, selected: index)
    }
}
