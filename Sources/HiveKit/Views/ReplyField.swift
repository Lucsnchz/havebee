import AppKit
import SwiftUI

/// Dónde escribir una respuesta: crece hasta ocho renglones, Enter manda, ⇧Enter baja de renglón y Esc cancela.
/// Es un NSTextView y no un `TextField`: al de SwiftUI, si la vista se acomoda mientras escribís, a veces le
/// vuelve a dar el teclado y selecciona todo (la tecla siguiente borraría lo escrito) o lo pierde.
struct ReplyField: NSViewRepresentable {
    @Binding var text: String
    /// Lo que se ve mientras está vacío.
    let placeholder: String
    /// Cómo lo nombra VoiceOver.
    let label: String
    let onSend: () -> Void
    let onCancel: () -> Void

    static let maxLines: CGFloat = 8

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = ReplyTextView(frame: .zero)
        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .systemFont(ofSize: HiveFont.Size.body)
        view.textColor = .labelColor
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = true
        view.autoresizingMask = .width
        // Van comandos y código: todo queda como lo escribís. El corrector propone «rpm» por «npm», y las
        // sugerencias en gris se aceptan con un espacio.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.inlinePredictionType = .no
        // Un borrador: se sigue desde el final.
        view.string = text
        view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.hasVerticalScroller = true
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.field = self
        guard let view = scroll.documentView as? ReplyTextView else { return }
        view.placeholder = placeholder
        view.setAccessibilityLabel(label)
        view.onSend = onSend
        view.onCancel = onCancel
        // Cambió por fuera (una respuesta guardada). Entra como si la escribieras, en un paso aparte: ⌘Z la
        // saca y deja lo que había.
        guard view.string != text, !view.hasMarkedText() else { return }
        view.breakUndoCoalescing()
        view.insertText(text, replacementRange: NSRange(location: 0, length: (view.string as NSString).length))
        view.breakUndoCoalescing()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, let font = (nsView.documentView as? NSTextView)?.font else { return nil }
        let line = NSLayoutManager().defaultLineHeight(for: font)
        // Un renglón vacío al final también se ve.
        let measured = (text.isEmpty || text.hasSuffix("\n") ? text + " " : text) as NSString
        let height = measured.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                           options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height
        return CGSize(width: width, height: ceil(min(max(height, line), line * Self.maxLines)))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var field: ReplyField
        init(_ field: ReplyField) { self.field = field }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, field.text != view.string else { return }
            field.text = view.string
        }
    }
}

extension View {
    /// El recuadro del campo.
    func replyBox() -> some View {
        padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

final class ReplyTextView: NSTextView {
    var placeholder = "" { didSet { if placeholder != oldValue { needsDisplay = true } } }
    var onSend: () -> Void = {}
    var onCancel: () -> Void = {}
    private var tookKeyboard = false

    /// Aparece porque tocaste «Responder» o «Responder a varias»: el teclado va ahí, una sola vez.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !tookKeyboard else { return }
        tookKeyboard = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            window?.makeFirstResponder(self)
        }
    }

    override func keyDown(with event: NSEvent) {
        // 36 es Enter y 76 el del teclado numérico. Con una letra a medio componer, Enter la confirma.
        guard event.keyCode == 36 || event.keyCode == 76, !hasMarkedText() else { return super.keyDown(with: event) }
        if event.modifierFlags.isDisjoint(with: [.shift, .option]) {
            if !event.isARepeat { onSend() }
        } else {
            insertNewlineIgnoringFieldEditor(nil)
        }
    }

    override func cancelOperation(_ sender: Any?) { onCancel() }
    override func insertTab(_ sender: Any?) { window?.selectNextKeyView(self) }
    override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(self) }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let font else { return }
        placeholder.draw(at: .zero, withAttributes: [.font: font, .foregroundColor: NSColor.placeholderTextColor])
    }
}
