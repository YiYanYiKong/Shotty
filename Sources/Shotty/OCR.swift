import AppKit
import NaturalLanguage
import Vision

// MARK: - 识别结果

struct OCRResult {
    let lines: [String]
    let languages: [NLLanguage]       // 按占比排序，以后翻译用来判断方向

    var text: String { lines.joined(separator: "\n") }

    var paragraph: String { Self.merge(lines) }

    /// 按选项输出：先过滤零碎行，再转标点，最后决定是否合并成一段
    func formatted(_ o: OCROptions) -> String {
        var ls = lines
        if o.skipJunk { ls = ls.filter(Self.isMeaningful) }
        if o.englishPunct { ls = ls.map(Self.toEnglishPunct) }
        return o.merge ? Self.merge(ls) : ls.joined(separator: "\n")
    }

    /// 合并成一段：中文之间直接连，英文之间加空格
    static func merge(_ lines: [String]) -> String {
        lines.reduce("") { acc, line in
            guard let last = acc.last, let first = line.first else { return acc + line }
            let needsSpace = last.isASCII && first.isASCII && last != "-" && !last.isWhitespace
            return acc + (needsSpace ? " " : "") + line
        }
    }

    /// 零碎行：汉字和字母数字加起来不到 2 个（多半是图标被认成的杂字，如「口 〈>」「n」）
    static func isMeaningful(_ line: String) -> Bool {
        line.unicodeScalars.filter { u in
            (0x4E00...0x9FFF).contains(u.value) || CharacterSet.alphanumerics.contains(u) && u.isASCII
        }.count >= 2
    }

    /// 中文标点转英文标点
    static func toEnglishPunct(_ line: String) -> String {
        let map: [Character: String] = ["，": ", ", "。": ". ", "：": ": ", "；": "; ", "！": "! ", "？": "? ",
                                        "、": ", ", "（": " (", "）": ") ", "【": " [", "】": "] ", "《": " <", "》": "> ",
                                        "“": "\"", "”": "\"", "‘": "'", "’": "'", "—": "-", "～": "~", "…": "..."]
        var out = line.reduce(into: "") { $0 += map[$1] ?? String($1) }
        while out.contains("  ") { out = out.replacingOccurrences(of: "  ", with: " ") }
        out = out.replacingOccurrences(of: "( ", with: "(").replacingOccurrences(of: " )", with: ")")
        return out.trimmingCharacters(in: .whitespaces)
    }

    var isEmpty: Bool { lines.isEmpty }

    var languageLabel: String {
        let names: [NLLanguage: String] = [.simplifiedChinese: "中文", .traditionalChinese: "繁體", .english: "English",
                                           .japanese: "日本語", .korean: "한국어"]
        let shown = languages.prefix(2).map { names[$0] ?? $0.rawValue }
        return shown.joined(separator: " · ")
    }
}

// MARK: - 结果窗口的选项（记住上次的选择）

struct OCROptions {
    var merge = false        // 合并成一段
    var englishPunct = false // 中文标点转英文
    var skipJunk = false     // 忽略零碎行
    var continuous = false   // 连续识别：新结果追加到同一个窗口
    var pinned = true        // 置顶

    private static let keys = ["merge", "englishPunct", "skipJunk", "continuous", "pinned"].map { "ocr." + $0 }

    static var saved: OCROptions {
        get {
            let d = UserDefaults.standard
            var o = OCROptions()
            func b(_ i: Int, _ def: Bool) -> Bool { d.object(forKey: keys[i]) as? Bool ?? def }
            o.merge = b(0, false); o.englishPunct = b(1, false); o.skipJunk = b(2, false)
            o.continuous = b(3, false); o.pinned = b(4, true)
            return o
        }
        set {
            let d = UserDefaults.standard
            for (k, v) in zip(keys, [newValue.merge, newValue.englishPunct, newValue.skipJunk, newValue.continuous, newValue.pinned]) {
                d.set(v, forKey: k)
            }
        }
    }
}

// MARK: - 识别

/// 文字识别：系统 Vision 框架，离线，中英文
enum OCR {
    static func recognize(_ image: CGImage, completion: @escaping (OCRResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            req.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try? handler.perform([req])
            let lines = joinLines(req.results ?? [])
            let result = OCRResult(lines: lines, languages: detectLanguages(lines.joined(separator: "\n")))
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func recognize(fileURL url: URL, completion: @escaping (OCRResult) -> Void) {
        guard let img = NSImage(contentsOf: url) else { completion(OCRResult(lines: [], languages: [])); return }
        var r = CGRect(origin: .zero, size: img.size)
        guard let cg = img.cgImage(forProposedRect: &r, context: nil, hints: nil) else {
            completion(OCRResult(lines: [], languages: [])); return
        }
        recognize(cg, completion: completion)
    }

    /// 按字符数统计各文字系统的占比（混排时系统识别只给主导语言，会漏掉另一种），占 15% 以上的都列出
    private static func detectLanguages(_ text: String) -> [NLLanguage] {
        var counts: [NLLanguage: Int] = [:]
        var han = ""
        for u in text.unicodeScalars {
            switch u.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF: counts[.simplifiedChinese, default: 0] += 1; han.unicodeScalars.append(u)
            case 0x3040...0x30FF: counts[.japanese, default: 0] += 1
            case 0xAC00...0xD7AF: counts[.korean, default: 0] += 1
            case 0x41...0x5A, 0x61...0x7A: counts[.english, default: 0] += 1
            default: break
            }
        }
        // 汉字再细分简繁
        if counts[.simplifiedChinese] != nil {
            let rec = NLLanguageRecognizer()
            rec.languageConstraints = [.simplifiedChinese, .traditionalChinese]
            rec.processString(han)
            if rec.dominantLanguage == .traditionalChinese {
                counts[.traditionalChinese] = counts.removeValue(forKey: .simplifiedChinese)
            }
        }
        let total = max(1, counts.values.reduce(0, +))
        return counts.filter { Double($0.value) / Double(total) >= 0.15 }
            .sorted { $0.value > $1.value }.map(\.key)
    }

    /// 按从上到下排行；同一行里（垂直方向重叠）的片段按从左到右用空格拼起来
    private static func joinLines(_ obs: [VNRecognizedTextObservation]) -> [String] {
        let items = obs.compactMap { o -> (box: CGRect, text: String)? in
            guard let t = o.topCandidates(1).first?.string else { return nil }
            return (o.boundingBox, t)   // 归一化坐标，原点在左下
        }.sorted { $0.box.midY > $1.box.midY }

        var lines: [[(box: CGRect, text: String)]] = []
        for it in items {
            if let last = lines.last?.last,
               abs(last.box.midY - it.box.midY) < min(last.box.height, it.box.height) * 0.5 {
                lines[lines.count - 1].append(it)
            } else {
                lines.append([it])
            }
        }
        return lines.map { $0.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ") }
    }
}

// MARK: - 结果窗口

/// 右下角浮出的识别结果卡片：原文、译文都可编辑；顶部「原文 | 译文」切换（⌘T），复制的是当前显示的那页
final class OCRPanel: NSPanel, NSTextViewDelegate {
    private static var open: [OCRPanel] = []
    private let translator = TranslatorHost()
    private let targetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// 原文（含手动修改）；在原文页时以文本框为准
    private var originalText = ""
    /// 译文缓存：对应的原文 + 目标语言 + 内容（含手动修改）
    private var translation: (source: String, target: String, text: String)?
    private var showingTranslation: Bool { tabs.selectedSegment == 1 }
    /// 关窗后把焦点还给这个 app（识别时 Shotty 临时到前台，才能接回车 / Esc）
    private var previousApp: NSRunningApplication?

    private var segments: [OCRResult] = []      // 连续识别时多段结果
    private var options = OCROptions.saved
    private let textView = NSTextView()
    private let scroll = NSScrollView()
    private let langChip = NSTextField(labelWithString: "")
    private let tabs = NSSegmentedControl(labels: ["原文", "译文"], trackingMode: .selectOne, target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private var toggles: [NSButton] = []
    private let copyButton = NSButton(title: "复制", target: nil, action: nil)
    private let copyCloseButton = NSButton(title: "复制并关闭", target: nil, action: nil)
    private let spinner = NSProgressIndicator()

    static func showRecognizing(image: CGImage, returnFocusTo prev: NSRunningApplication? = nil) {
        let p = target(prev)
        OCR.recognize(image) { [weak p] r in p?.add(r) }
    }

    static func showRecognizing(fileURL: URL) {
        let p = target(nil)
        OCR.recognize(fileURL: fileURL) { [weak p] r in p?.add(r) }
    }

    /// 连续识别开着、并且已有窗口时，追加到那个窗口；否则新开一个
    /// 拿键盘焦点；系统有时不会立刻放行切到前台，稍后再试一次
    private func grabFocus() {
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        for delay in [0.1, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isVisible, !self.isKeyWindow else { return }
                NSApp.activate(ignoringOtherApps: true)
                self.makeKeyAndOrderFront(nil)
            }
        }
    }

    private static func target(_ prev: NSRunningApplication?) -> OCRPanel {
        let me = NSRunningApplication.current
        let front = prev ?? NSWorkspace.shared.frontmostApplication
        let returnTo = (front == nil || front == me) ? nil : front
        if OCROptions.saved.continuous, let p = open.last, p.isVisible {
            p.setLoading(true)
            if p.previousApp == nil { p.previousApp = returnTo }
            p.grabFocus()
            return p
        }
        let p = OCRPanel()
        p.previousApp = returnTo
        open.append(p)
        p.alphaValue = 0
        p.grabFocus()   // 让窗口能接回车 / Esc；关窗后还焦点
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; p.animator().alphaValue = 1 }
        return p
    }

    init() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        let size = NSSize(width: 480, height: 340)
        // 放在右下角缩略图上方，右边和缩略图对齐
        let rect = NSRect(x: vf.maxX - size.width - 16, y: vf.minY + 16 + 216, width: size.width, height: size.height)
        super.init(contentRect: rect,
                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        level = options.pinned ? .floating : .normal
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        minSize = NSSize(width: 440, height: 240)
        buildUI()
        setLoading(true)
    }

    override var canBecomeKey: Bool { true }

    // MARK: 布局

    private func buildUI() {
        let bg = NSVisualEffectView()
        bg.material = .popover
        bg.blendingMode = .behindWindow
        bg.state = .active
        contentView = bg

        // 顶部：标题 + 语言 + 原文/译文
        let icon = NSImageView(image: NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: nil)!)
        icon.contentTintColor = .controlAccentColor
        let title = NSTextField(labelWithString: "识别结果")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        langChip.font = .systemFont(ofSize: 11, weight: .medium)
        langChip.textColor = .secondaryLabelColor
        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.selectedSegment = 0
        tabs.controlSize = .small
        tabs.setWidth(52, forSegment: 0)
        tabs.setWidth(52, forSegment: 1)
        tabs.setEnabled(TranslatorHost.isAvailable, forSegment: 1)
        tabs.setToolTip("原文（⌘T 切换）", forSegment: 0)
        tabs.setToolTip(TranslatorHost.isAvailable ? "系统离线翻译（⌘T 切换）" : "翻译需要 macOS 15 或更新版本", forSegment: 1)
        // 目标语言：只在译文页显示
        targetPopup.controlSize = .small
        targetPopup.font = .systemFont(ofSize: 11)
        for t in TranslateTarget.allCases {
            targetPopup.addItem(withTitle: t == .auto ? "译成：自动" : "译成：\(t.title)")
            targetPopup.lastItem?.representedObject = t.rawValue
        }
        targetPopup.selectItem(at: TranslateTarget.allCases.firstIndex(of: TranslateTarget.saved) ?? 0)
        targetPopup.target = self
        targetPopup.action = #selector(targetChanged)
        targetPopup.toolTip = "自动：原文是中文就译成英文，否则译成简体中文"
        targetPopup.isHidden = true
        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [icon, title, langChip, headerSpacer, targetPopup, tabs])
        header.spacing = 6

        // 正文：圆角卡片里的可编辑文本
        textView.isRichText = false
        textView.delegate = self
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 14)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        textView.defaultParagraphStyle = para
        textView.typingAttributes = [.font: NSFont.systemFont(ofSize: 14), .paragraphStyle: para, .foregroundColor: NSColor.labelColor]
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let card = NSView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.55).cgColor
        card.layer?.borderWidth = 0.5
        card.layer?.borderColor = NSColor.separatorColor.cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(scroll)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(spinner)

        // 选项行
        let defs: [(String, String, Bool)] = [
            ("合并成一段", "去掉换行，适合从 PDF、网页截的段落", options.merge),
            ("英文标点", "把中文标点（，。：（）等）换成英文标点", options.englishPunct),
            ("忽略零碎行", "去掉只有一两个字符的行（多半是图标被认成的杂字）", options.skipJunk),
            ("连续识别", "开着时，再次识别的内容追加到这个窗口", options.continuous),
            ("置顶", "窗口保持在最上层", options.pinned),
        ]
        for (i, d) in defs.enumerated() {
            let b = NSButton(checkboxWithTitle: d.0, target: self, action: #selector(optionChanged(_:)))
            b.tag = i
            b.controlSize = .small
            b.font = .systemFont(ofSize: 11)
            b.toolTip = d.1
            b.state = d.2 ? .on : .off
            toggles.append(b)
        }
        let optionRow = NSStackView(views: toggles)
        optionRow.spacing = 12

        // 底部：状态 + 按钮
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        copyButton.target = self
        copyButton.action = #selector(copyTapped)
        copyButton.bezelStyle = .push
        copyButton.toolTip = "复制，窗口保留"
        copyCloseButton.target = self
        copyCloseButton.action = #selector(copyCloseTapped)
        copyCloseButton.bezelStyle = .push
        // 回车不挂在按钮上（会抢在文本框前面，⇧回车也会触发），由 keyDown 和文本框代理处理
        copyCloseButton.toolTip = "复制并关闭（回车）；编辑文字时用 ⇧回车 换行"
        let footSpacer = NSView()
        footSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [status, footSpacer, copyButton, copyCloseButton])
        footer.spacing = 8

        // 看不见的 SwiftUI 视图，用来调系统翻译（缺语言包时系统下载提示附在这个窗口上）
        translator.view.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        bg.addSubview(translator.view)

        for v in [header, card, optionRow, footer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            bg.addSubview(v)
        }
        NSLayoutConstraint.activate([
            // 标题行和关闭按钮（红点）同一行，左边让开
            header.topAnchor.constraint(equalTo: bg.topAnchor, constant: 7),
            header.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 30),
            header.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -12),
            header.heightAnchor.constraint(equalToConstant: 22),
            card.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            card.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 12),
            card.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -12),
            optionRow.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 10),
            optionRow.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 14),
            optionRow.trailingAnchor.constraint(lessThanOrEqualTo: bg.trailingAnchor, constant: -12),
            footer.topAnchor.constraint(equalTo: optionRow.bottomAnchor, constant: 8),
            footer.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 14),
            footer.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -10),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: card.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            spinner.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])
    }

    private func setLoading(_ on: Bool) {
        if on { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        spinner.isHidden = !on
        if on { status.stringValue = segments.isEmpty ? "正在识别…" : "正在识别，结果会追加到下面…" }
        copyButton.isEnabled = !on && !segments.isEmpty
        copyCloseButton.isEnabled = copyButton.isEnabled
    }

    // MARK: 结果

    func add(_ r: OCRResult) {
        if !r.isEmpty { segments.append(r) }
        setLoading(false)
        let langs = segments.flatMap(\.languages).reduce(into: [NLLanguage]()) { if !$0.contains($1) { $0.append($1) } }
        langChip.stringValue = OCRResult(lines: [], languages: langs).languageLabel
        if segments.isEmpty {
            textView.string = ""
            status.stringValue = "没有识别到文字"
            return
        }
        render()
        makeFirstResponder(nil)
        if showingTranslation {
            translateNow()
            return
        }
        copyText(textView.string)
        status.stringValue = r.isEmpty ? "这次没有识别到文字 · \(summary)" : "已复制 · \(summary) · 回车关闭"
        textView.scrollToEndOfDocument(nil)
    }

    private var summary: String {
        let all = segments.map { $0.formatted(options) }
        let chars = all.joined().filter { !$0.isWhitespace }.count
        let lines = all.joined(separator: "\n").split(separator: "\n").count
        return (segments.count > 1 ? "\(segments.count) 段 · " : "") + "\(lines) 行 · \(chars) 字"
    }

    var currentText: String { textView.string }

    /// 按当前选项重新生成原文（手动改过的内容会被覆盖）
    private func render() {
        originalText = segments.map { $0.formatted(options) }.joined(separator: "\n\n")
        if !showingTranslation { textView.string = originalText }
    }

    // MARK: 翻译

    private var mainLanguage: NLLanguage? {
        segments.flatMap(\.languages).first
    }

    private var targetID: String {
        let t = TranslateTarget(rawValue: targetPopup.selectedItem?.representedObject as? String ?? "") ?? .auto
        return t.resolved(source: mainLanguage)
    }

    /// 切到译文页或原文 / 目标语言变了时调用：有缓存直接显示，否则请求翻译
    private func translateNow() {
        let src = originalText, target = targetID
        if let t = translation, t.source == src, t.target == target {
            showTranslated(t.text, target: target)
            return
        }
        guard !src.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            textView.string = ""
            status.stringValue = "没有可翻译的文字"
            return
        }
        textView.string = ""
        spinner.isHidden = false
        spinner.startAnimation(nil)
        copyButton.isEnabled = false
        copyCloseButton.isEnabled = false
        status.stringValue = "正在翻译成 \(TranslateTarget.name(of: target))…"
        translator.translate(src, source: mainLanguage, target: target) { [weak self] r in
            guard let self else { return }
            self.spinner.stopAnimation(nil)
            self.spinner.isHidden = true
            guard self.showingTranslation, self.originalText == src, self.targetID == target else { return }
            switch r {
            case .success(let text):
                self.translation = (src, target, text)
                self.showTranslated(text, target: target)
            case .failure(let e):
                // 失败就回到原文页，提示原因
                self.tabs.selectedSegment = 0
                self.targetPopup.isHidden = true
                self.textView.string = self.originalText
                self.copyButton.isEnabled = !self.segments.isEmpty
                self.copyCloseButton.isEnabled = self.copyButton.isEnabled
                self.status.stringValue = e.message
            }
        }
    }

    private func showTranslated(_ text: String, target: String) {
        textView.string = text
        copyButton.isEnabled = true
        copyCloseButton.isEnabled = true
        copyText(text)
        status.stringValue = "已复制译文 · \(TranslateTarget.name(of: target)) · 回车关闭"
        textView.scrollToBeginningOfDocument(nil)
    }

    /// 离开当前页前，把文本框里的手动修改存回去
    private func stashEdits(wasTranslation: Bool) {
        if wasTranslation {
            if let t = translation { translation = (t.source, t.target, textView.string) }
        } else {
            originalText = textView.string
        }
    }

    @objc private func targetChanged() {
        let t = TranslateTarget(rawValue: targetPopup.selectedItem?.representedObject as? String ?? "") ?? .auto
        TranslateTarget.saved = t
        stashEdits(wasTranslation: true)
        if showingTranslation { translateNow() }
    }

    private func copyText(_ t: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t, forType: .string)
    }

    /// 文本框里：回车 = 复制并关闭；⇧回车 / ⌥回车 = 换行
    func textView(_ tv: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard sel == #selector(NSResponder.insertNewline(_:)) else { return false }
        let mods = lastKeyModifiers
        if mods.contains(.shift) || mods.contains(.option) {
            tv.insertNewlineIgnoringFieldEditor(nil)
        } else if copyCloseButton.isEnabled {
            copyCloseTapped()
        }
        return true
    }

    @objc private func optionChanged(_ b: NSButton) {
        let on = b.state == .on
        switch b.tag {
        case 0: options.merge = on
        case 1: options.englishPunct = on
        case 2: options.skipJunk = on
        case 3: options.continuous = on
        case 4: options.pinned = on; level = on ? .floating : .normal
        default: break
        }
        OCROptions.saved = options
        if b.tag <= 2, !segments.isEmpty {
            render()
            if showingTranslation { translateNow(); return }
            copyText(textView.string)
            status.stringValue = "已复制 · \(summary)"
        }
    }

    private var lastTab = 0
    @objc private func tabChanged() {
        let now = tabs.selectedSegment
        guard now != lastTab else { return }
        stashEdits(wasTranslation: lastTab == 1)
        lastTab = now
        targetPopup.isHidden = now != 1
        if now == 1 {
            translateNow()
        } else {
            translator.cancel()
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            textView.string = originalText
            copyButton.isEnabled = !segments.isEmpty
            copyCloseButton.isEnabled = copyButton.isEnabled
            if !segments.isEmpty {
                copyText(originalText)
                status.stringValue = "已复制 · \(summary) · 回车关闭"
            }
        }
    }

    /// ⌘T：原文 / 译文 切换
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.shift, .option, .command, .control])
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "t", tabs.isEnabled(forSegment: 1),
           !segments.isEmpty {
            tabs.selectedSegment = showingTranslation ? 0 : 1
            tabChanged()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc private func copyTapped() {
        copyText(textView.string)
        status.stringValue = showingTranslation ? "已复制译文" : "已复制 · \(summary)"
    }

    @objc private func copyCloseTapped() {
        copyText(textView.string)
        close()
    }

    /// 最近一次按键的修饰键（文本框代理里用来区分回车和 ⇧回车）
    private var lastKeyModifiers: NSEvent.ModifierFlags = []
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown { lastKeyModifiers = event.modifierFlags }
        super.sendEvent(event)
    }

    /// 焦点不在文本框时：回车 = 复制并关闭
    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.shift, .option, .command, .control])
        if [36, 76].contains(event.keyCode), mods.isEmpty, copyCloseButton.isEnabled {
            copyCloseTapped()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func close() {
        translator.cancel()
        super.close()
        OCRPanel.open.removeAll { $0 === self }
        // 没有别的 Shotty 窗口在用时，把焦点还给原来的 app
        let busy = NSApp.windows.contains { $0.isVisible && $0.canBecomeKey && !($0 is ThumbnailPanel) && $0 !== self
            && !($0 is OCRPanel) && $0.className != "NSStatusBarWindow" }
        if !busy, OCRPanel.open.isEmpty { previousApp?.activate() }
    }

    /// 自检用
    static var debugLast: OCRPanel? { open.last }
    var debugTextView: NSTextView? { textView }
    var debugStatus: String { status.stringValue }
    func debugShowTranslation() { tabs.selectedSegment = 1; tabChanged() }
}
