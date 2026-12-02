import AppKit

/// 贴图：把截图钉在所有窗口最上层，可拖动；双击或 Esc 关闭。
/// 从截图钉的图出现在原来截图的位置（看起来像「冻住」了那块屏幕），其他来源放在屏幕中间。
/// 鼠标移上去：左上角关闭按钮、底部透明度滑块。滚轮 / 双指捏合缩放，⌥+滚轮也能调透明度；右键菜单：复制、保存、标注、识别文字、透明度、鼠标穿透、原始大小、关闭。
/// 鼠标穿透打开后点击会直接落到下面的窗口，从菜单栏「钉图」里恢复。
final class PinWindow: NSPanel {
    private(set) static var open: [PinWindow] = []
    private let image: NSImage
    private(set) var url: URL
    private var toast: NSView!
    private var toastLabel: NSTextField!
    private var sliderBar: NSVisualEffectView!
    private var slider: NSSlider!
    private var closeButton: NSButton!

    /// 截图时记下的屏幕位置（按文件路径），钉图时用；只在内存里，重启就没了
    static var captureRects: [String: NSRect] = [:]
    static func remember(rect: NSRect, for url: URL) { captureRects[url.standardizedFileURL.path] = rect }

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
        let rect = PinWindow.initialRect(for: image, url: url)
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
        buildSlider()
        buildCloseButton()
        buildToast()
    }

    /// 有截图位置就放回原处（超出屏幕的部分挪回来），否则放在鼠标所在屏幕中间、最大占 60%
    private static func initialRect(for image: NSImage, url: URL) -> NSRect {
        if var r = captureRects[url.standardizedFileURL.path], r.width >= 1, r.height >= 1,
           let screen = NSScreen.screens.first(where: { $0.frame.intersects(r) }) {
            let vf = screen.visibleFrame
            r.size.height = r.width * image.size.height / max(1, image.size.width)   // 标注后尺寸可能略有变化，按图片比例
            r.origin.x = min(max(r.minX, vf.minX), max(vf.minX, vf.maxX - r.width))
            r.origin.y = min(max(r.minY, vf.minY), max(vf.minY, vf.maxY - r.height))
            return r
        }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        let s = min(1, vf.width * 0.6 / image.size.width, vf.height * 0.6 / image.size.height)
        let size = NSSize(width: image.size.width * s, height: image.size.height * s)
        return NSRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height)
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

    func setOpacity(_ a: CGFloat) {
        alphaValue = min(1, max(0.15, a))
        slider?.doubleValue = Double(alphaValue)
    }

    // MARK: 底部透明度滑块（鼠标移上来才出现）

    private func buildSlider() {
        sliderBar = NSVisualEffectView()
        sliderBar.material = .hudWindow
        sliderBar.blendingMode = .withinWindow
        sliderBar.state = .active
        sliderBar.wantsLayer = true
        sliderBar.layer?.cornerRadius = 8
        sliderBar.alphaValue = 0
        let icon = NSImageView(image: NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: "透明度")!
            .withSymbolConfiguration(.init(pointSize: 9, weight: .regular))!)
        icon.contentTintColor = .secondaryLabelColor
        icon.frame = NSRect(x: 7, y: 2, width: 12, height: 12)
        slider = NSSlider(value: 1, minValue: 0.15, maxValue: 1, target: self, action: #selector(sliderMoved))
        slider.controlSize = .mini
        slider.isContinuous = true
        slider.toolTip = "透明度"
        sliderBar.addSubview(icon)
        sliderBar.addSubview(slider)
        contentView?.addSubview(sliderBar)
        layoutSlider()
    }

    private func layoutSlider() {
        guard let cv = contentView, let sliderBar else { return }
        // 长条扁平：宽度占钉图大半（最多 320），高 16
        let w = min(320, cv.bounds.width * 0.7, cv.bounds.width - 16), h: CGFloat = 16
        sliderBar.isHidden = w < 80 || cv.bounds.height < 40   // 钉得太小就不显示，用右键或 ⌥+滚轮
        sliderBar.frame = NSRect(x: (cv.bounds.width - w) / 2, y: 6, width: w, height: h)
        slider.frame = NSRect(x: 22, y: 1, width: w - 30, height: 14)
        closeButton?.frame = NSRect(x: 6, y: cv.bounds.height - 6 - 20, width: 20, height: 20)
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(frameRect, display: flag)
        layoutSlider()
    }

    func setControlsVisible(_ on: Bool) {
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.15
            sliderBar.animator().alphaValue = on ? 1 : 0
            closeButton.animator().alphaValue = on ? 1 : 0
        }
    }

    /// 左上角关闭按钮，和缩略图的一样：白色小圆
    private func buildCloseButton() {
        let img = NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭")!
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))!
        let b = NSButton(image: img, target: self, action: #selector(closeTapped))
        b.isBordered = false
        b.bezelStyle = .regularSquare
        b.wantsLayer = true
        b.layer?.backgroundColor = NSColor(white: 1, alpha: 0.9).cgColor
        b.layer?.cornerRadius = 10
        b.layer?.borderWidth = 0.5
        b.layer?.borderColor = NSColor(white: 0, alpha: 0.18).cgColor
        b.contentTintColor = NSColor(white: 0.2, alpha: 1)
        b.toolTip = "关闭（也可以双击或 Esc）"
        b.alphaValue = 0
        closeButton = b
        contentView?.addSubview(b)
        layoutSlider()
    }

    @objc private func sliderMoved() { setOpacity(CGFloat(slider.doubleValue)) }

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
        if on { setControlsVisible(false) }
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
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { (window as? PinWindow)?.setControlsVisible(true) }
    override func mouseExited(with event: NSEvent) { (window as? PinWindow)?.setControlsVisible(false) }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { (window as? PinWindow)?.closePin() }
        else { window?.performDrag(with: event) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { (window as? PinWindow)?.contextMenu() }
}
