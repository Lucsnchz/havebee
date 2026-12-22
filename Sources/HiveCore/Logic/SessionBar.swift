import CoreGraphics

/// Qué botones entran en la barra de arriba de una sesión. Ninguno pierde el nombre ni se corta: los que no entran
/// pasan enteros a «Acciones».
public enum SessionBar {
    /// Los que pueden pasar, en el orden en que se van: primero los de menos uso. «Cambios» se va antes que «Historial»
    /// porque también se abre desde la barra de abajo. `context` es el porcentaje de contexto, y `status` el estado, que
    /// solo va con el árbol: es el último porque ahí también está el ícono de su fila.
    public enum Item: CaseIterable, Sendable {
        case remote, site, commands, newSession, changes, history, context, status
    }

    /// Los que quedan en la barra. `widths`: cuánto ocupa cada uno de los que tiene esta sesión. `keeping`: los que no
    /// se van aunque no entren.
    public static func shown(_ widths: [Item: CGFloat], room: CGFloat, keeping: Set<Item> = []) -> Set<Item> {
        var shown = Set(widths.keys)
        var needed = widths.values.reduce(0, +)
        for item in Item.allCases where needed > room && shown.contains(item) && !keeping.contains(item) {
            shown.remove(item)
            needed -= widths[item] ?? 0
        }
        return shown
    }
}
