import SwiftUI
import class SwiftTerm.TerminalView

enum TerminalModifier: String { case control = "Ctrl", alt = "Alt", shift = "Shift" }

@MainActor final class SessionTerminal: TerminalView {
    weak var session: Session?
    weak var workspace: Workspace?

    // SwiftTerm can handle taps in mouse mode or select text without asking for
    // first responder. Observe its recognizers without competing with them.
    func installPaneSelection() {
        for gesture in gestureRecognizers ?? [] where gesture is UITapGestureRecognizer || gesture is UILongPressGestureRecognizer {
            gesture.addTarget(self, action: #selector(selectTouchedPane(_:)))
        }
    }
    @objc private func selectTouchedPane(_ gesture: UIGestureRecognizer) {
        guard gesture.state == .began || gesture.state == .ended, let session, session.state == .online else { return }
        workspace?.selectPane(session)
    }
    private var acceptsInput: Bool {
        guard let session, let workspace else { return false }
        return workspace.tab == .terminal && !workspace.chatPresented && !workspace.switcherPresented
            && workspace.active === session && session.state == .online && session.pendingPaste == nil
    }
    override var hasText: Bool { acceptsInput || super.hasText }
    override func becomeFirstResponder() -> Bool {
        guard let session, let workspace, workspace.tab == .terminal, !workspace.chatPresented,
              !workspace.switcherPresented, window != nil, session.state == .online else { return false }
        workspace.selectPane(session)
        guard acceptsInput else { return false }
        return super.becomeFirstResponder()
    }
    private func consume() -> Set<TerminalModifier> {
        let flags = session?.modifiers ?? []
        if !flags.isEmpty { session?.modifiers.removeAll() }
        return flags
    }
    override func insertText(_ text: String) {
        guard acceptsInput else { return }
        let flags = consume()
        guard !flags.isEmpty, text.utf8.count == 1 else { super.insertText(text); return }
        controlModifier = flags.contains(.control)
        metaModifier = flags.contains(.alt) && !controlModifier
        if flags.contains(.alt), controlModifier { send(txt: "\u{1b}") }
        super.insertText(flags.contains(.shift) ? text.uppercased() : text)
        controlModifier = false
        metaModifier = false
    }
    override func deleteBackward() {
        guard acceptsInput else { return }
        if consume().contains(.alt) { send(txt: "\u{1b}") }
        super.deleteBackward()
    }
    override func paste(_ sender: Any?) {
        guard acceptsInput, let session else { return }
        _ = consume()
        if UserDefaults.standard.bool(forKey: "terminal.confirmPaste"), let text = UIPasteboard.general.string {
            if text.contains(where: \.isNewline) {
                session.pendingPaste = .init(text: text, generation: session.generation)
            } else {
                session.pasteConfirmed(text)
            }
            return
        }
        super.paste(sender)
    }
    func press(_ key: String) {
        guard acceptsInput, let session else { return }
        if let flag = TerminalModifier(rawValue: key) {
            if !session.modifiers.insert(flag).inserted { session.modifiers.remove(flag) }
            return
        }
        let flags = consume()
        let parameter = 1 + (flags.contains(.shift) ? 1 : 0) + (flags.contains(.alt) ? 2 : 0) + (flags.contains(.control) ? 4 : 0)
        if parameter > 1, let code = ["↑":"A","↓":"B","→":"C","←":"D","Home":"H","End":"F"][key] {
            send(txt: "\u{1b}[1;\(parameter)\(code)")
            return
        }
        switch key {
        case "Enter" where flags.isEmpty:
            if markedTextRange != nil { unmarkText() }
            insertText("\n")
        case "F1","F2","F3","F4":
            let suffix = ["F1": "P","F2": "Q","F3": "R","F4": "S"][key] ?? "P"
            send(txt: parameter == 1 ? "\u{1b}O" + suffix : "\u{1b}[1;\(parameter)" + suffix)
        case "F5","F6","F7","F8","F9","F10","F11","F12":
            let number = ["F5":15,"F6":17,"F7":18,"F8":19,"F9":20,"F10":21,"F11":23,"F12":24][key] ?? 15
            let modifier = parameter == 1 ? "" : ";\(parameter)"
            send(txt: "\u{1b}[\(number)\(modifier)~")
        case "↑": sendKeyUp()
        case "↓": sendKeyDown()
        case "←": sendKeyLeft()
        case "→": sendKeyRight()
        case "Home": sendKeyHome()
        case "End": sendKeyEnd()
        case "Tab" where flags.contains(.shift): send(txt: "\u{1b}[Z")
        case "PgUp", "PgDn", "Del":
            let number = key == "Del" ? 3 : (key == "PgUp" ? 5 : 6)
            let modifier = parameter == 1 ? "" : ";\(parameter)"
            send(txt: "\u{1b}[\(number)\(modifier)~")
        default:
            let sequences = ["Esc":"\u{1b}", "Tab":"\t", "Ctrl+C":"\u{03}", "Ctrl+D":"\u{04}",
                             "Ctrl+L":"\u{0c}", "Ctrl+Z":"\u{1a}", "Enter":"\r"]
            if let value = sequences[key] {
                send(txt: (flags.contains(.alt) ? "\u{1b}" : "") + value)
            } else if key.utf8.count == 1 {
                if !flags.isEmpty { session.modifiers = flags }
                insertText(key)
            } else { send(txt: key) }
        }
    }
}

private enum KeyOrder {
    static let standard = ["Esc","Tab","Alt","Ctrl","Ctrl+C","←","↑","↓","|","→","Shift","Home","End","PgUp","PgDn","Del","Ctrl+D","Ctrl+L","Ctrl+Z","Enter","F1","F2","F3","F4","F5","F6","F7","F8","F9","F10","F11","F12"]
    static let initial = standard.joined(separator: "\n")
}

struct TerminalKeyBar: View {
    let session: Session
    @AppStorage("terminal.keys") private var order = KeyOrder.initial
    @AppStorage("terminal.twoRows") private var twoRows = true
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .subheadline) private var scaledHeight: CGFloat = 36
    private var keyHeight: CGFloat { min(52, max(36, scaledHeight)) }
    private var count: Int { twoRows && height != .compact && !type.isAccessibilitySize ? 2 : 1 }
    private func button(_ key: String) -> some View {
        let armed = TerminalModifier(rawValue: key).map { session.modifiers.contains($0) } ?? false
        return Button { session.terminal.press(key) } label: {
            Text(verbatim: key).fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.65)
                .padding(.horizontal, 8).frame(minWidth: 48, minHeight: keyHeight)
                .foregroundStyle(armed ? Color.white : Color.primary)
                .background(armed ? Color.clay : Color(uiColor: .secondarySystemFill), in: Capsule())
        }.accessibilityAddTraits(armed ? .isSelected : [])
    }
    var body: some View {
        HStack(spacing: 5) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(keyHeight), spacing: 5), count: count), spacing: 5) {
                    ForEach(order.components(separatedBy: "\n"), id: \.self) { key in button(key) }
                }
            }.frame(height: count == 2 ? 2 * keyHeight + 5 : keyHeight)
            Divider().frame(height: 26)
            Button { session.terminal.paste(nil) } label: {
                Image(systemName: "doc.on.clipboard").frame(width: 40, height: 44)
            }.accessibilityLabel("粘贴")
            Button {
                let term = session.terminal
                if term.isFirstResponder { _ = term.resignFirstResponder() }
                else { _ = term.becomeFirstResponder() }
            } label: { Image(systemName: "keyboard").frame(width: 40, height: 44) }
            .accessibilityLabel("切换键盘")
        }.font(.subheadline).dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .buttonStyle(.plain).padding(.horizontal, 8).padding(.vertical, 4)
    }
}

enum TerminalPalette: String, CaseIterable {
    case system = "跟随系统", paper = "纸白", dark = "夜幕", dusk = "暮紫", ocean = "海蓝", forest = "松绿", solar = "暖沙"
    var colors: (UIColor, UIColor) {
        switch self {
        case .system: return (.systemBackground, .label)
        case .paper: return (.white, .black)
        case .dark: return (.black, .white)
        case .dusk: return (UIColor(red: 0.15, green: 0.13, blue: 0.22, alpha: 1), .init(white: 0.94, alpha: 1))
        case .ocean: return (UIColor(red: 0.02, green: 0.13, blue: 0.21, alpha: 1), .init(white: 0.94, alpha: 1))
        case .forest: return (UIColor(red: 0.03, green: 0.13, blue: 0.1, alpha: 1), .systemMint)
        case .solar: return (UIColor(red: 1, green: 0.96, blue: 0.86, alpha: 1), .darkGray)
        }
    }
}

struct TerminalPreferences: View {
    @AppStorage("fontSize") private var fontSize = 13.0
    @AppStorage("terminal.look") private var appearance = TerminalPalette.system.rawValue
    @AppStorage("terminal.keys") private var order = KeyOrder.initial
    @AppStorage("terminal.twoRows") private var twoRows = true
    @AppStorage("terminal.focus") private var autoFocus = true
    @AppStorage("terminal.secure") private var secure = false
    @AppStorage("terminal.mouse") private var mouse = true
    @AppStorage("terminal.confirmPaste") private var confirmPaste = false
    @State private var text = ""
    private var keys: [String] { order.split(separator: "\n").map(String.init) }

    var body: some View {
        Form {
            Section("终端显示") {
                Stepper("字号  \(Int(fontSize)) pt", value: $fontSize, in: 6...24)
                Picker("配色", selection: $appearance) {
                    ForEach(TerminalPalette.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                }
                let palette = (TerminalPalette(rawValue: appearance) ?? .system).colors
                Text(verbatim: "netcatty ~ $ echo hello\nhello").font(.system(size: fontSize, design: .monospaced))
                    .foregroundStyle(Color(uiColor: palette.1)).padding().frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: palette.0), in: RoundedRectangle(cornerRadius: 10))
                Toggle("两排快捷键", isOn: $twoRows)
                Toggle("连接成功后打开键盘", isOn: $autoFocus)
                Toggle("使用安全键盘", isOn: $secure)
                Toggle("粘贴多行文本前确认", isOn: $confirmPaste)
                Toggle("终端接收鼠标事件", isOn: $mouse)
            }
            Section {
                TextField("自定义文本（请勿填写密码）", text: $text)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                Button("添加快捷键") {
                    order = (keys + [text]).joined(separator: "\n")
                    text = ""
                }.disabled(keys.contains(text) || text.isEmpty || text.count > 36 ||
                           text.rangeOfCharacter(from: .controlCharacters) != nil)
                ForEach(keys, id: \.self) { Text($0) }
                    .onMove { indices, destination in
                        var list = keys
                        list.move(fromOffsets: indices, toOffset: destination)
                        order = list.joined(separator: "\n")
                    }.onDelete { indices in
                        var list = keys
                        list.remove(atOffsets: indices)
                        order = list.isEmpty ? KeyOrder.initial : list.joined(separator: "\n")
                    }
                Button("恢复默认快捷键") { order = KeyOrder.initial }
            } header: { Text("快捷键排序") } footer: {
                Text("点击编辑可拖动调整顺序，向左滑动可移除。Ctrl、Alt 和 Shift 对下一次输入生效。")
            }
        }.navigationTitle("终端与快捷键").navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
    }
}
