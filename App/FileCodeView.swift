import UIKit
import SwiftUI

struct FileCodeView: View {
    @Binding var text: String
    @Binding var size: Double
    @State private var view = NumberedTextView()
    @State private var pinch: Double?
    @AppStorage("editor.highlight") private var highlight = true
    @AppStorage("editor.wrap") private var wrap = true

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 20) {
                Button("撤销", systemImage: "arrow.uturn.backward") { view.undoManager?.undo() }
                Button("重做", systemImage: "arrow.uturn.forward") { view.undoManager?.redo() }
                Button("搜索与替换", systemImage: "magnifyingglass") {
                    view.becomeFirstResponder()
                    view.findInteraction?.presentFindNavigator(showingReplace: false)
                }
                Spacer()
                Toggle("自动换行", systemImage: "text.wrap", isOn: $wrap).toggleStyle(.button)
                Toggle("代码高亮", systemImage: "highlighter", isOn: $highlight).toggleStyle(.button)
            }.labelStyle(.iconOnly)
            EditableCode(text: $text, view: view, size: size, highlight: highlight, wrap: wrap)
                .simultaneousGesture(MagnifyGesture().onChanged { gesture in
                    let initial = pinch ?? size
                    pinch = initial
                    size = min(26, max(10, (initial * gesture.magnification).rounded()))
                }.onEnded { _ in pinch = nil })
        }
    }
}

private final class NumberedTextView: UITextView {
    var highlight = true
    private var starts = [0]
    private static let tokens = try? NSRegularExpression(
        pattern: #"(?:^|\s)(?:#|//)[^\n]*|"(?:\\.|[^"\\\n])*"|'[^'\n]*'|\b(?:let|const|func|function|return|class|var|def|import|if|then|else|fi|for|while|do|done|true|false|null|nil|async|await|try|throw)\b"#,
        options: .anchorsMatchLines)

    func decorate() {
        guard markedTextRange == nil else { return }
        let value = textStorage.string as NSString
        starts = [0]
        var pos = 0
        while pos < value.length {
            let next = NSMaxRange(value.lineRange(for: NSRange(location: pos, length: 0)))
            if next <= pos { break }
            pos = next
            if pos < value.length || value.character(at: pos - 1) == 10 { starts.append(pos) }
        }
        let range = NSRange(location: 0, length: value.length)
        textStorage.beginEditing()
        textStorage.addAttribute(.foregroundColor, value: UIColor.label, range: range)
        if highlight && value.length <= 200_000 {
            Self.tokens?.enumerateMatches(in: value as String, range: range) { match, _, _ in
                guard let range = match?.range else { return }
                let word = value.substring(with: range).trimmingCharacters(in: .whitespaces)
                let color: UIColor = word.hasPrefix("#") || word.hasPrefix("//") ? .systemGreen :
                    word.hasPrefix("\"") || word.hasPrefix("'") ? .systemOrange : .systemIndigo
                self.textStorage.addAttribute(.foregroundColor, value: color, range: range)
            }
        }
        textStorage.endEditing()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        guard let font else { return }
        let visible = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -textContainerInset.left, dy: -textContainerInset.top),
                                                in: textContainer)
        let range = layoutManager.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: max(9, font.pointSize - 3), weight: .medium),
            .foregroundColor: UIColor.secondaryLabel
        ]
        let limit = NSMaxRange(range)
        for (index, start) in starts.enumerated() {
            if start < range.location { continue }
            if start > limit { break }
            let fragment: CGRect
            if start < textStorage.length {
                let glyph = layoutManager.glyphIndexForCharacter(at: start)
                fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            } else { fragment = layoutManager.extraLineFragmentRect }
            let label = String(index + 1) as NSString
            let x = textContainerInset.left - label.size(withAttributes: attributes).width - 4
            label.draw(at: CGPoint(x: x, y: fragment.minY + textContainerInset.top + 1), withAttributes: attributes)
        }
    }
}

private struct EditableCode: UIViewRepresentable {
    @Binding var text: String
    let view: NumberedTextView
    var size: Double
    var highlight: Bool
    var wrap: Bool

    final class Coordinator: NSObject, UITextViewDelegate {
        let text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }
        func textViewDidChange(_ textView: UITextView) {
            text.wrappedValue = textView.text
            (textView as? NumberedTextView)?.decorate()
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator($text) }
    func makeUIView(context: Context) -> NumberedTextView {
        view.delegate = context.coordinator
        view.isFindInteractionEnabled = true
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartDashesType = .no
        view.smartQuotesType = .no
        view.spellCheckingType = .no
        view.text = text
        view.backgroundColor = .secondarySystemBackground
        view.layer.cornerRadius = 10
        view.alwaysBounceVertical = true
        view.contentMode = .redraw
        view.font = nil
        return view
    }
    func updateUIView(_ uiView: NumberedTextView, context: Context) {
        guard uiView.markedTextRange == nil else { return }
        if uiView.font?.pointSize != CGFloat(size) || uiView.highlight != highlight ||
            uiView.textContainer.widthTracksTextView != wrap || uiView.textContainerInset.left < 25 {
            uiView.font = .monospacedSystemFont(ofSize: size, weight: .regular)
            uiView.textContainerInset = UIEdgeInsets(top: 10, left: max(38, size * 4), bottom: 12, right: 6)
            uiView.textContainer.widthTracksTextView = wrap
            uiView.textContainer.size = CGSize(width: wrap ? max(1, uiView.bounds.width - uiView.textContainerInset.left - 6) : 100_000,
                                                height: CGFloat.greatestFiniteMagnitude)
            uiView.alwaysBounceHorizontal = !wrap
            uiView.highlight = highlight
            uiView.decorate()
        }
    }
}
