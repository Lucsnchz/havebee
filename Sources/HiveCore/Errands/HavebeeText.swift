import Foundation

/// Lo que Havebee le escribe a un agente por su cuenta. Lleva una marca: así ni el agente ni el historial lo toman por
/// algo que escribiste vos.
public enum HavebeeText {
    static let mark = "[Havebee]"

    /// Se le pide que siga cuando se libera el límite o pasó un error.
    public static var goOn: String { mark + " " + String(localized: "Seguí con lo que estabas haciendo.", comment: "Se le escribe al agente") }

    public static func isOurs(_ text: String) -> Bool { text.hasPrefix(mark) || InterruptedWork.isPrompt(text) }
}
