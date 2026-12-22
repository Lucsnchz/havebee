import HiveCore
import SwiftUI

/// Cápsula abajo al centro para deshacer lo último (por ejemplo: Archivaste «Claude 2» · Deshacer).
/// Se va sola a los pocos segundos; ⌘Z hace lo mismo.
struct UndoToastView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let action = store.undoAction {
                HStack(spacing: 10) {
                    Text(action.message)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    // Un aviso suelto (por ejemplo, qué se copió a un worktree nuevo) no se deshace.
                    if action.canUndo {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Button("Deshacer") { store.performUndo() }
                            .buttonStyle(.plain)
                            .fontWeight(.semibold)
                            .foregroundStyle(Theme.accent)
                            .help("Deshacer (⌘Z)")
                    }
                    Button {
                        store.dismissUndo()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Cerrar")
                }
                .font(.system(size: 12.5))
                .padding(.leading, 16)
                .padding(.trailing, 12)
                .padding(.vertical, 9)
                .hiveFloating(dark: true)
                .transition(.floating(from: .bottom, reduceMotion: reduceMotion))
                .id(action.id)
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.undoAction?.id)
    }
}
