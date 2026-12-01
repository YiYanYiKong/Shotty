import AppKit

/// 贴图：把截图钉在所有窗口最上层，可拖动；双击或 Esc 关闭。
/// 滚轮 / 双指捏合缩放，⌥+滚轮调透明度；右键菜单：复制、保存、标注、识别文字、透明度、鼠标穿透、原始大小、关闭。
/// 鼠标穿透打开后点击会直接落到下面的窗口，从菜单栏「钉图」里恢复。
final class PinWindow: NSPanel {
    private(set) static var open: [PinWindow] = []
    private let image: NSImage
    private(set) var url: URL
    private var toast: NSView!
    private var toastLabel: NSTextField!

    static var anyClickThrough: Bool { open.contains { $0.ignoresMouseEvents } }

    static func pin(url: URL) {
        guard let image = NSImage(contentsOf: url) else { return }
        let w = PinWindow(image: image, url: url)
        open.append(w)
        w.makeKeyAndOrderFront(nil)
    }

    static func restoreAllClicks() {
        for w in open where w.ignoresMouseEvents { w.setClickThrough(false) }
    }

    static func closeAll() { open.forEach { $0.closePin() } }

    init(image: NSImage, url: URL) {
        self.image = image
        self.url = url
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        let s = min(1, vf.width * 0.6 / image.size.width, vf.height * 0.6 / image.size.height)
        let size = NSSize(width: image.size.width * s, height: image.size.height * s)
        let rect = NSRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        level = .floating
        hasShadow = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentAspectRatio = image.size
        let iv = PinImageView()
        iv.image = image
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.wantsLayer = true
        iv.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.6).cgColor
        iv.layer?.borderWidth = 1
        contentView = iv
        buildToast()
    }

    override var canBecomeKey: Bool { true }

    // MARK: 键盘 / 滚轮 / 捏合

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { closePin() } // Esc
        else if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" { copyImage() }
        else { super.keyDown(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
        if event.modifierFlags.contains(.option) {
            // ⌥+滚轮：透明度
            setOpacity(alphaValue + delta * 0.005)
            flash("透明度 \(Int((alphaValue * 100).rounded()))%")
            return
        }
        zoom(by: 1 + delta * 0.01)
    }

    override func magnify(with event: NSEvent) { zoom(by: 1 + event.magnification) }

    private func zoom(by factor: CGFloat) {
        var f = frame
        let newW = max(60, min(f.width * factor, image.size.width * 3))
        let newH = newW * image.size.height / image.size.width
        f.origin.x += (f.width - newW) / 2
        f.origin.y += (f.height - newH) / 2
        f.size = NSSize(width: newW, height: newH)
        setFrame(f, display: true)
    }

    private func setOpacity(_ a: CGFloat) { alphaValue = min(1, max(0.15, a)) }

    // MARK: 右键菜单

    func contextMenu() -> NSMenu {
        let m = NSMenu()
        func add(_ title: String, _ sel: Selector, _ symbol: String? = nil, to menu: NSMenu? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            i.target = self
            if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            (menu ?? m).addItem(i)
            return i
        }
        _ = add("复制", #selector(copyImage), "doc.on.doc")
        let inFolder = url.deletingLastPathComponent().standardizedFileURL.path == Prefs.saveFolder.standardizedFileURL.path
        _ = add(inFolder ? "在 Finder 中显示" : "保存到截图文件夹", #selector(saveTapped), inFolder ? "folder" : "square.and.arrow.down")
        _ = add("标注", #selector(editTapped), "pencil.tip.crop.circle")
        _ = add("识别文字", #selector(ocrTapped), "text.viewfinder")
        m.addItem(.separator())
        let opacity = NSMenuItem(title: "透明度", action: nil, keyEquivalent: "")
        opacity.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: nil)
        let sub = NSMenu()
        for p in [100, 75, 50, 25] {
            let i = add("\(p)%", #selector(opacityTapped(_:)), to: sub)
            i.tag = p
            i.state = Int((alphaValue * 100).rounded()) == p ? .on : .off
        }
        sub.addItem(.separator())
        let hint = NSMenuItem(title: "⌥ + 滚轮可微调", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        sub.addItem(hint)
        opacity.submenu = sub
        m.addItem(opacity)
        let through = add("鼠标穿透", #selector(clickThroughTapped), "cursorarrow.motionlines")
        through.toolTip = "点击直接落到下面的窗口；从菜单栏 Shotty →「钉图」恢复"
        _ = add("原始大小", #selector(actualSizeTapped), "1.magnifyingglass")
        m.addItem(.separator())
        _ = add("关闭", #selector(closeTapped), "xmark")
        return m
    }

    @objc func copyImage() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([image])
        flash("已复制")
    }

    /// 缓存里的截图：移到截图文件夹；其他（编辑器临时钉的图等）：复制一份进去
    @objc private func saveTapped() {
        let folder = Prefs.saveFolder
        if url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path {
            NSWorkspace.shared.activateFileViewerSelecting([url]); return
        }
        if History.isInCache(url), let dest = ShotActions.save(url) {
            url = dest
        } else {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let dest = History.uniqueURL(folder.appendingPathComponent(History.newCaptureURL().lastPathComponent))
            guard (try? FileManager.default.copyItem(at: url, to: dest)) != nil else { NSSound.beep(); return }
            url = dest
            History.shared.add(dest)
        }
        flash("已保存")
    }

    @objc private func editTapped() { EditorWindowController.open(url: url) }
    @objc private func ocrTapped() { OCRPanel.showRecognizing(fileURL: url) }
    @objc private func opacityTapped(_ i: NSMenuItem) { setOpacity(CGFloat(i.tag) / 100) }
    @objc private func clickThroughTapped() {
        setClickThrough(true)
        if alphaValue > 0.9 { setOpacity(0.6) }    // 穿透时一般是拿来对照，默认调淡一点
        flash("已穿透 · 菜单栏「钉图」恢复")
    }
    @objc private func actualSizeTapped() {
        var f = frame
        f.origin.x += (f.width - image.size.width) / 2
        f.origin.y += (f.height - image.size.height) / 2
        f.size = image.size
        setFrame(f, display: true)
    }
    @objc private func closeTapped() { closePin() }

    func setClickThrough(_ on: Bool) {
        ignoresMouseEvents = on
        (contentView as? NSImageView)?.layer?.borderColor = (on ? NSColor.systemOrange : NSColor.controlAccentColor)
            .withAlphaComponent(0.6).cgColor
        if !on { flash("已恢复点击") }
    }

    func closePin() {
        orderOut(nil)
        PinWindow.open.removeAll { $0 === self }
    }

    // MARK: 提示

    private func buildToast() {
        toastLabel = NSTextField(labelWithString: "")
        toastLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        toastLabel.textColor = .white
        toast = NSView()
        toast.addSubview(toastLabel)
        toast.wantsLayer = true
        toast.layer?.backgroundColor = NSColor(white: 0, alpha: 0.7).cgColor
        toast.layer?.cornerRadius = 8
        toast.alphaValue = 0
        contentView?.addSubview(toast)
    }

    private var toastWork: DispatchWorkItem?
    func flash(_ text: String) {
        guard let cv = contentView else { return }
        toastLabel.stringValue = text
        toastLabel.sizeToFit()
        let lw = toastLabel.frame.width, lh = toastLabel.frame.height
        let w = lw + 20, h = lh + 10
        toastLabel.frame.origin = NSPoint(x: 10, y: 5)   // 上下各留 5，文字居中
        toast.frame = NSRect(x: (cv.bounds.width - w) / 2, y: (cv.bounds.height - h) / 2, width: w, height: h)
        toast.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        toast.alphaValue = 1
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { $0.duration = 0.25; self?.toast.animator().alphaValue = 0 }
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }
}

private final class PinImageView: NSImageView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { (window as? PinWindow)?.closePin() }
        else { window?.performDrag(with: event) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { (window as? PinWindow)?.contextMenu() }
}
