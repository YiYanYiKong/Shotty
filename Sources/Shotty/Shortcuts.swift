import AppKit
import Carbon.HIToolbox

// MARK: - 快捷键数据

/// 一个快捷键：虚拟键码 + 修饰键（Cocoa 的 ModifierFlags 原始值，只保留 ⌘⌃⌥⇧）
struct Shortcut: Equatable {
    var keyCode: Int
    var modifiers: NSEvent.ModifierFlags

    init(keyCode: Int, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection([.command, .control, .option, .shift])
    }

    var carbonModifiers: Int {
        var m = 0
        if modifiers.contains(.command) { m |= cmdKey }
        if modifiers.contains(.control) { m |= controlKey }
        if modifiers.contains(.option) { m |= optionKey }
        if modifiers.contains(.shift) { m |= shiftKey }
        return m
    }

    /// 显示用，如「⌃⌥A」（顺序同系统：⌃⌥⇧⌘）
    var display: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + (Self.keyNames[keyCode]?.label ?? "?")
    }

    var isFunctionKey: Bool { (Self.keyNames[keyCode]?.menuKey.unicodeScalars.first?.value ?? 0) >= 0xF700 }

    /// 菜单项右边显示快捷键
    func apply(to item: NSMenuItem) {
        guard let k = Self.keyNames[keyCode] else { return }
        item.keyEquivalent = k.menuKey
        item.keyEquivalentModifierMask = modifiers
    }

    static func isSupported(_ keyCode: Int) -> Bool { keyNames[keyCode] != nil }

    // 存储：「键码:修饰键」，清除时存空字符串
    var stored: String { "\(keyCode):\(modifiers.rawValue)" }
    init?(stored: String) {
        let p = stored.split(separator: ":")
        guard p.count == 2, let k = Int(p[0]), let m = UInt(p[1]) else { return nil }
        self.init(keyCode: k, modifiers: NSEvent.ModifierFlags(rawValue: m))
    }

    /// 支持的键：字母、数字、F1–F12、空格和常用符号。label 显示用，menuKey 给菜单用
    private static let keyNames: [Int: (label: String, menuKey: String)] = {
        var d: [Int: (String, String)] = [:]
        let letters: [(Int, String)] = [
            (kVK_ANSI_A, "A"), (kVK_ANSI_B, "B"), (kVK_ANSI_C, "C"), (kVK_ANSI_D, "D"), (kVK_ANSI_E, "E"),
            (kVK_ANSI_F, "F"), (kVK_ANSI_G, "G"), (kVK_ANSI_H, "H"), (kVK_ANSI_I, "I"), (kVK_ANSI_J, "J"),
            (kVK_ANSI_K, "K"), (kVK_ANSI_L, "L"), (kVK_ANSI_M, "M"), (kVK_ANSI_N, "N"), (kVK_ANSI_O, "O"),
            (kVK_ANSI_P, "P"), (kVK_ANSI_Q, "Q"), (kVK_ANSI_R, "R"), (kVK_ANSI_S, "S"), (kVK_ANSI_T, "T"),
            (kVK_ANSI_U, "U"), (kVK_ANSI_V, "V"), (kVK_ANSI_W, "W"), (kVK_ANSI_X, "X"), (kVK_ANSI_Y, "Y"),
            (kVK_ANSI_Z, "Z"),
            (kVK_ANSI_0, "0"), (kVK_ANSI_1, "1"), (kVK_ANSI_2, "2"), (kVK_ANSI_3, "3"), (kVK_ANSI_4, "4"),
            (kVK_ANSI_5, "5"), (kVK_ANSI_6, "6"), (kVK_ANSI_7, "7"), (kVK_ANSI_8, "8"), (kVK_ANSI_9, "9"),
            (kVK_ANSI_Minus, "-"), (kVK_ANSI_Equal, "="), (kVK_ANSI_LeftBracket, "["), (kVK_ANSI_RightBracket, "]"),
            (kVK_ANSI_Semicolon, ";"), (kVK_ANSI_Quote, "'"), (kVK_ANSI_Comma, ","), (kVK_ANSI_Period, "."),
            (kVK_ANSI_Slash, "/"), (kVK_ANSI_Backslash, "\\"), (kVK_ANSI_Grave, "`"),
        ]
        for (k, s) in letters { d[k] = (s, s.lowercased()) }
        d[kVK_Space] = ("空格", " ")
        let fkeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (i, k) in fkeys.enumerated() {
            d[k] = ("F\(i + 1)", String(Character(UnicodeScalar(NSF1FunctionKey + i)!)))
        }
        return d
    }()
}

/// 三个可设置的全局快捷键
enum ShortcutAction: String, CaseIterable {
    case capture, ocr, history

    var title: String {
        switch self {
        case .capture: "截图"
        case .ocr: "识别文字"
        case .history: "截图历史"
        }
    }

    var defaultShortcut: Shortcut {
        switch self {
        case .capture: Shortcut(keyCode: kVK_ANSI_A, modifiers: [.control, .option])
        case .ocr: Shortcut(keyCode: kVK_ANSI_O, modifiers: [.control, .option])
        case .history: Shortcut(keyCode: kVK_ANSI_H, modifiers: [.control, .option])
        }
    }

    /// 自检时换成独立的设置，不动真实设置
    static var defaults = UserDefaults.standard
    private var key: String { "shortcut." + rawValue }

    /// nil = 用户清除了（不设快捷键）
    var shortcut: Shortcut? {
        get {
            guard let s = Self.defaults.string(forKey: key) else { return defaultShortcut }
            return Shortcut(stored: s)
        }
        nonmutating set { Self.defaults.set(newValue?.stored ?? "", forKey: key) }
    }

    func resetToDefault() { Self.defaults.removeObject(forKey: key) }
}

// MARK: - 注册

/// 统一注册这三个全局快捷键；设置窗口录制时先暂停，避免按到旧快捷键直接截图
@MainActor
final class ShortcutCenter {
    static let shared = ShortcutCenter()
    private var keys: [ShortcutAction: HotKey] = [:]
    private var handlers: [ShortcutAction: () -> Void] = [:]
    /// 注册失败的（多半被别的软件占用）
    private(set) var failed: Set<ShortcutAction> = []

    func configure(_ handlers: [ShortcutAction: () -> Void]) {
        self.handlers = handlers
        reload()
    }

    func reload() {
        keys.removeAll()
        failed.removeAll()
        for a in ShortcutAction.allCases {
            guard let s = a.shortcut, let h = handlers[a] else { continue }
            if let hk = HotKey(keyCode: s.keyCode, modifiers: s.carbonModifiers, handler: h) {
                keys[a] = hk
            } else {
                failed.insert(a)
            }
        }
    }

    func suspend() { keys.removeAll() }

    /// 和系统快捷键（系统设置 → 键盘 → 键盘快捷键 里开着的）冲突时返回 true
    static func conflictsWithSystem(_ s: Shortcut) -> Bool {
        var arr: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&arr) == noErr, let list = arr?.takeRetainedValue() as? [[String: Any]] else { return false }
        let mods = s.carbonModifiers
        return list.contains { d in
            guard (d[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                  let code = d[kHISymbolicHotKeyCode as String] as? Int,
                  let m = d[kHISymbolicHotKeyModifiers as String] as? Int else { return false }
            let relevant = cmdKey | controlKey | optionKey | shiftKey
            return code == s.keyCode && (m & relevant) == mods
        }
    }
}

// MARK: - 设置窗口

@MainActor
final class ShortcutsWindowController: NSWindowController, NSWindowDelegate {
    private static var current: ShortcutsWindowController?
    private var recorders: [ShortcutAction: ShortcutRecorder] = [:]
    private let message = NSTextField(wrappingLabelWithString: "")

    static func show() {
        if current == nil { current = ShortcutsWindowController() }
        NSApp.activate(ignoringOtherApps: true)
        current?.window?.center()
        current?.showWindow(nil)
        current?.window?.makeKeyAndOrderFront(nil)
    }

    /// 自检用
    static var debugCurrent: ShortcutsWindowController? { current }
    func debugRecorder(_ a: ShortcutAction) -> ShortcutRecorder? { recorders[a] }
    var debugMessage: String { message.stringValue }

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 230),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "快捷键"
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        guard let content = window?.contentView else { return }
        let grid = NSGridView()
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        for a in ShortcutAction.allCases {
            let label = NSTextField(labelWithString: a.title + "：")
            label.alignment = .right
            let r = ShortcutRecorder(action: a)
            r.onChange = { [weak self] msg in self?.show(msg) }
            recorders[a] = r
            let clear = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "清除")!,
                                 target: r, action: #selector(ShortcutRecorder.clear))
            clear.isBordered = false
            clear.contentTintColor = .tertiaryLabelColor
            clear.toolTip = "清除（不用快捷键）"
            grid.addRow(with: [label, r, clear])
        }
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        for i in 0..<grid.numberOfRows { grid.row(at: i).yPlacement = .center }

        let hint = NSTextField(wrappingLabelWithString: "点一下右边的框，再按新的组合键。需要包含 ⌘、⌃ 或 ⌥（F1–F12 可以单独用）；Esc 取消。")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 11)
        message.textColor = .systemOrange
        let reset = NSButton(title: "恢复默认", target: self, action: #selector(resetAll))
        reset.controlSize = .small

        for v in [grid, hint, message, reset] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            hint.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 16),
            hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            hint.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            message.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 6),
            message.leadingAnchor.constraint(equalTo: hint.leadingAnchor),
            message.trailingAnchor.constraint(equalTo: hint.trailingAnchor),
            reset.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            reset.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
        showFailures()
    }

    private func show(_ msg: String?) {
        message.stringValue = msg ?? ""
        if msg == nil { showFailures() }
    }

    private func showFailures() {
        let f = ShortcutAction.allCases.filter { ShortcutCenter.shared.failed.contains($0) }
        if !f.isEmpty {
            message.stringValue = f.map(\.title).joined(separator: "、") + " 的快捷键注册失败，可能被别的软件占用，换一个试试"
        }
    }

    @objc private func resetAll() {
        ShortcutAction.allCases.forEach { $0.resetToDefault() }
        ShortcutCenter.shared.reload()
        recorders.values.forEach { $0.refresh() }
        show(nil)
    }

    func windowWillClose(_ notification: Notification) {
        recorders.values.forEach { $0.stopRecording() }
    }
}

/// 快捷键录制框：点一下进入录制，按组合键保存；Esc 取消
@MainActor
final class ShortcutRecorder: NSButton {
    let shortcutAction: ShortcutAction
    var onChange: ((String?) -> Void)?
    private var monitor: Any?
    private(set) var isRecording = false

    init(action: ShortcutAction) {
        shortcutAction = action
        super.init(frame: .zero)
        bezelStyle = .push
        setButtonType(.momentaryPushIn)
        target = self
        self.action = #selector(toggle)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 150).isActive = true
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        if isRecording {
            title = "请按快捷键…"
        } else {
            title = shortcutAction.shortcut?.display ?? "未设置"
        }
    }

    @objc private func toggle() {
        isRecording ? stopRecording() : startRecording()
    }

    func startRecording() {
        // 同一时间只录一个
        superview?.subviews.compactMap { $0 as? ShortcutRecorder }.filter { $0 !== self }.forEach { $0.stopRecording() }
        isRecording = true
        refresh()
        ShortcutCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.isRecording else { return e }
            self.handle(keyCode: Int(e.keyCode), modifiers: e.modifierFlags)
            return nil
        }
        onChange?(nil)
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        refresh()
        ShortcutCenter.shared.reload()
    }

    @objc func clear() {
        stopRecording()
        shortcutAction.shortcut = nil
        ShortcutCenter.shared.reload()
        refresh()
        onChange?("已清除「\(shortcutAction.title)」的快捷键，可以从菜单栏使用")
    }

    /// 处理录到的按键；自检也直接调这个
    func handle(keyCode: Int, modifiers: NSEvent.ModifierFlags) {
        let s = Shortcut(keyCode: keyCode, modifiers: modifiers)
        if keyCode == kVK_Escape && s.modifiers.isEmpty {
            stopRecording(); onChange?(nil); return
        }
        guard Shortcut.isSupported(keyCode) else {
            onChange?("不支持这个键，换字母、数字、符号、空格或 F1–F12"); return
        }
        let hasMain = !s.modifiers.intersection([.command, .control, .option]).isEmpty
        guard hasMain || s.isFunctionKey else {
            onChange?("需要包含 ⌘、⌃ 或 ⌥（F1–F12 可以单独用）"); return
        }
        if let other = ShortcutAction.allCases.first(where: { $0 != shortcutAction && $0.shortcut == s }) {
            onChange?("\(s.display) 已经用在「\(other.title)」上了"); return
        }
        shortcutAction.shortcut = s
        stopRecording()
        if ShortcutCenter.shared.failed.contains(shortcutAction) {
            onChange?("\(s.display) 注册失败，可能被别的软件占用，换一个试试")
        } else if ShortcutCenter.conflictsWithSystem(s) {
            onChange?("已设为 \(s.display)，但它和系统快捷键冲突，可能按了没反应；可在 系统设置 → 键盘 → 键盘快捷键 里关掉系统那个")
        } else {
            onChange?(nil)
        }
    }
}
