import AppKit

/// 管理右下角的悬浮缩略图：可叠放多个，新的在最下面
final class ThumbnailManager {
    static let shared = ThumbnailManager()
    private var panels: [ThumbnailPanel] = []

    func show(url: URL, note: String? = nil) {
        guard let image = NSImage(contentsOf: url) else { return }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let panel = ThumbnailPanel(url: url, image: image, screen: screen)
        panels.insert(panel, at: 0)
        layout(animated: true)
        panel.present()
        if let note { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { panel.flash(note) } }
    }

    func remove(_ panel: ThumbnailPanel) {
        panels.removeAll { $0 === panel }
        layout(animated: true)
    }

    private func layout(animated: Bool) {
        var y: [ObjectIdentifier: CGFloat] = [:]
        var offsets: [NSScreen: CGFloat] = [:]
        for p in panels {
            let vf = p.targetScreen.visibleFrame
            let base = offsets[p.targetScreen] ?? (vf.minY + 16)
            y[ObjectIdentifier(p)] = base
            offsets[p.targetScreen] = base + p.frame.height + 10
        }
        for p in panels {
            let vf = p.targetScreen.visibleFrame
            let origin = NSPoint(x: vf.maxX - p.frame.width - 16, y: y[ObjectIdentifier(p)]!)
            p.homeOrigin = origin
            if p.isPresented {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = animated ? 0.2 : 0
                    p.animator().setFrame(NSRect(origin: origin, size: p.frame.size), display: true)
                }
            }
        }
    }
}

final class ThumbnailPanel: NSPanel {
    private(set) var url: URL
    let targetScreen: NSScreen
    var homeOrigin: NSPoint = .zero
    var isPresented = false
    private var timer: Timer?
    private var thumbView: ThumbnailView!
    static let lifetime: TimeInterval = 8

    init(url: URL, image: NSImage, screen: NSScreen) {
        self.url = url
        self.targetScreen = screen
        let size = Self.fitSize(for: image.size)
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        thumbView = ThumbnailView(image: image, panel: self)
        thumbView.frame = NSRect(origin: .zero, size: size)
        contentView = thumbView
        invalidateShadow()
    }

    override var canBecomeKey: Bool { false }

    /// 图片区尺寸跟图片比例走：放进 240×200 的框里，最小 120×90；外面再加一圈白边（类似系统截图缩略图）。
    /// 只有比例超出这个范围（长截图、细长条）时才裁：高图留顶部、宽图留左边，不留黑边
    static let maxSize = NSSize(width: 240, height: 200)
    static let minSize = NSSize(width: 120, height: 90)
    static func fitSize(for img: NSSize) -> NSSize {
        let iw = max(img.width, 1), ih = max(img.height, 1)
        let k = min(maxSize.width / iw, maxSize.height / ih)
        let w = min(maxSize.width, max(minSize.width, iw * k))
        let h = min(maxSize.height, max(minSize.height, ih * k))
        let f = ThumbnailView.frameInset * 2
        return NSSize(width: w.rounded() + f, height: h.rounded() + f)
    }

    func present() {
        // 从屏幕右边滑入
        let start = NSPoint(x: targetScreen.visibleFrame.maxX + 10, y: homeOrigin.y)
        setFrameOrigin(start)
        alphaValue = 0
        orderFrontRegardless()
        isPresented = true
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.32
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1.15, 0.4, 1) // 轻微回弹
            animator().setFrame(NSRect(origin: homeOrigin, size: frame.size), display: true)
            animator().alphaValue = 1
        }
        restartTimer()
    }

    func restartTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.lifetime, repeats: false) { [weak self] _ in
            self?.dismiss(slide: true)
        }
        thumbView?.startCountdown(Self.lifetime)
    }

    func pauseTimer() { timer?.invalidate(); timer = nil; thumbView?.stopCountdown() }

    func dismiss(slide: Bool) {
        timer?.invalidate()
        guard isPresented else { return }
        isPresented = false
        ThumbnailManager.shared.remove(self)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            if slide { animator().setFrame(NSRect(origin: NSPoint(x: targetScreen.visibleFrame.maxX + 10, y: frame.minY), size: frame.size), display: true) }
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in self?.orderOut(nil) })
    }

    // MARK: 按钮动作
    func edit() { dismiss(slide: false); EditorWindowController.open(url: url) }
    func copy() { Clipboard.copyFile(url); thumbView.flash("已复制") }
    func closeWithoutDelete() { dismiss(slide: true) }
    func ocr() { OCRPanel.showRecognizing(fileURL: url) }
    func pin() { dismiss(slide: false); PinWindow.pin(url: url) }
    func reveal() { NSWorkspace.shared.activateFileViewerSelecting([url]); dismiss(slide: false) }
    func flash(_ text: String) { thumbView.flash(text) }
    /// 保存到截图文件夹：从缓存搬过去，之后不会被清理
    func save() {
        guard let dest = ShotActions.save(url) else { NSSound.beep(); return }
        url = dest
        thumbView.refreshSaveState()
        thumbView.flash("已保存")
        restartTimer()
    }
    func trash() {
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        History.shared.remove(url)
        dismiss(slide: true)
    }
}

/// 缩略图内容：拖出去就是文件；单击进入标注；悬停时出现半透明遮罩和按钮
final class ThumbnailView: NSView, NSDraggingSource {
    private let image: NSImage
    private weak var panel: ThumbnailPanel?
    private var hoverLayer: NSView!       // 悬停遮罩 + 按钮
    private var hoverButtons: [NSButton] = []
    private var pillStack: NSStackView!
    private var cornerButtons: [NSButton] = []
    private var saveOrRevealButton: NSButton?   // 左上、右上、左下、右下
    private var toast: NSView!
    private var toastLabel: NSTextField!
    private let progress = CALayer()      // 底部倒计时细条
    private var downPoint: NSPoint?
    private var dragStarted = false
    private static let radius: CGFloat = 10
    /// 白边宽度（类似系统截图缩略图的相框）
    static let frameInset: CGFloat = 4
    private var imageView: FillImageView!

    init(image: NSImage, panel: ThumbnailPanel) {
        self.image = image
        self.panel = panel
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.white.cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor(white: 0, alpha: 0.12).cgColor

        let iv = FillImageView(image: image)
        iv.wantsLayer = true
        iv.layer?.cornerRadius = Self.radius - Self.frameInset
        iv.layer?.cornerCurve = .continuous
        iv.layer?.masksToBounds = true
        iv.layer?.backgroundColor = NSColor(white: 0.92, alpha: 1).cgColor   // 透明图（带阴影的窗口）垫浅灰
        imageView = iv
        addSubview(iv)

        progress.backgroundColor = NSColor(white: 0, alpha: 0.28).cgColor   // 画在底部白边里
        progress.anchorPoint = .zero
        progress.cornerRadius = 1
        layer?.addSublayer(progress)

        buildHoverLayer()
        buildToast()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let inner = bounds.insetBy(dx: Self.frameInset, dy: Self.frameInset)
        imageView.frame = inner
        hoverLayer.frame = inner
        // 矮的卡片（扁图）三个按钮横排，否则竖排
        pillStack.orientation = inner.height < 132 ? .horizontal : .vertical
        // 角上按钮放在遮罩里（坐标相对图片区）
        let d: CGFloat = 22, inset: CGFloat = 6
        let xs = [inset, inner.width - inset - d], ys = [inner.height - inset - d, inset] // 非翻转坐标：上、下
        for (i, b) in cornerButtons.enumerated() {
            b.frame = CGRect(x: xs[i % 2], y: ys[i / 2], width: d, height: d)
        }
        toast.frame.origin = CGPoint(x: (bounds.width - toast.frame.width) / 2, y: (bounds.height - toast.frame.height) / 2)
    }

    // MARK: 外观

    private func buildHoverLayer() {
        hoverLayer = NSView()
        hoverLayer.wantsLayer = true
        hoverLayer.layer?.backgroundColor = NSColor(white: 0, alpha: 0.42).cgColor
        hoverLayer.layer?.cornerRadius = Self.radius - Self.frameInset
        hoverLayer.layer?.cornerCurve = .continuous
        hoverLayer.alphaValue = 0
        hoverLayer.autoresizingMask = [.width, .height]
        addSubview(hoverLayer)

        // 中间两个主按钮
        let copy = pill("复制", #selector(copyTapped))
        let edit = pill("标注", #selector(editTapped))
        let ocr = pill("识别文字", #selector(ocrTapped))
        let mid = NSStackView(views: [copy, edit, ocr])
        mid.orientation = .vertical
        mid.spacing = 5
        pillStack = mid
        mid.translatesAutoresizingMaskIntoConstraints = false
        hoverLayer.addSubview(mid)

        // 四个角的小圆按钮
        let close = circle("xmark", "关闭（文件保留）", #selector(closeTapped))
        let pin = circle("pin.fill", "钉在屏幕上", #selector(pinTapped))
        let trash = circle("trash", "删除", #selector(trashTapped))
        // 右下角：还在缓存里时是「保存」，保存后变成「在 Finder 中显示」
        let folder = circle("folder", "在 Finder 中显示", #selector(revealOrSaveTapped))
        saveOrRevealButton = folder
        cornerButtons = [close, pin, trash, folder]
        refreshSaveState()
        NSLayoutConstraint.activate([
            mid.centerXAnchor.constraint(equalTo: hoverLayer.centerXAnchor),
            mid.centerYAnchor.constraint(equalTo: hoverLayer.centerYAnchor),
        ])
    }

    private func pill(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.isBordered = false
        b.bezelStyle = .regularSquare
        b.wantsLayer = true
        b.layer?.backgroundColor = NSColor(white: 1, alpha: 0.95).cgColor
        b.layer?.cornerRadius = 12
        b.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor(white: 0.1, alpha: 1),
        ])
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 72).isActive = true
        b.heightAnchor.constraint(equalToConstant: 24).isActive = true
        hoverButtons.append(b)
        return b
    }

    private func circle(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!
            .withSymbolConfiguration(.init(pointSize: 10, weight: .bold))!
        let b = NSButton(image: img, target: self, action: action)
        b.isBordered = false
        b.bezelStyle = .regularSquare
        b.wantsLayer = true
        b.layer?.backgroundColor = NSColor(white: 1, alpha: 0.9).cgColor
        b.layer?.cornerRadius = 11
        b.contentTintColor = NSColor(white: 0.15, alpha: 1)
        b.toolTip = tip
        b.imagePosition = .imageOnly
        hoverLayer.addSubview(b)
        hoverButtons.append(b)
        return b
    }

    private func buildToast() {
        toastLabel = NSTextField(labelWithString: "")
        toastLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        toastLabel.textColor = NSColor(white: 0.1, alpha: 1)
        toast = NSView(frame: NSRect(x: 0, y: 0, width: 84, height: 28))
        toast.wantsLayer = true
        toast.layer?.backgroundColor = NSColor(white: 1, alpha: 0.95).cgColor
        toast.layer?.cornerRadius = 14
        toast.alphaValue = 0
        let icon = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)!)
        icon.contentTintColor = .systemGreen
        let row = NSStackView(views: [icon, toastLabel])
        row.spacing = 4
        row.frame = toast.bounds.insetBy(dx: 10, dy: 4)
        toast.addSubview(row)
        addSubview(toast)
    }

    func startCountdown(_ duration: TimeInterval) {
        let full = CGRect(x: 0, y: 0, width: bounds.width - Self.frameInset * 2 - 8, height: 2)
        progress.removeAllAnimations()
        progress.isHidden = false
        progress.frame = CGRect(x: Self.frameInset + 4, y: 1, width: 0, height: 2)
        let a = CABasicAnimation(keyPath: "bounds.size.width")
        a.fromValue = full.width
        a.toValue = 0
        a.duration = duration
        progress.add(a, forKey: "countdown")
    }

    func stopCountdown() {
        progress.removeAllAnimations()
        progress.isHidden = true
    }

    private func setHover(_ on: Bool) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            hoverLayer.animator().alphaValue = on ? 1 : 0
        }
    }

    func flash(_ text: String) {
        toastLabel.stringValue = text
        setHover(false)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; toast.animator().alphaValue = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; self.toast.animator().alphaValue = 0 }
        }
    }

    // MARK: 悬停 / 按钮

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if hoverLayer.alphaValue > 0.5, var v = hoverLayer.hitTest(local) {
            while !(v is NSButton), let sup = v.superview, sup !== self { v = sup }
            if v is NSButton { return v }
        }
        return self
    }

    override func mouseEntered(with event: NSEvent) {
        setHover(true)
        panel?.pauseTimer()
    }

    override func mouseExited(with event: NSEvent) {
        setHover(false)
        panel?.restartTimer()
    }

    /// 自检用：直接显示悬停状态
    func debugShowHover() { hoverLayer.alphaValue = 1; stopCountdown() }

    @objc private func editTapped() { panel?.edit() }
    @objc private func copyTapped() { panel?.copy() }
    @objc private func ocrTapped() { panel?.ocr() }
    @objc private func pinTapped() { panel?.pin() }
    @objc private func revealOrSaveTapped() {
        guard let panel else { return }
        if History.isInCache(panel.url) { panel.save() } else { panel.reveal() }
    }

    func refreshSaveState() {
        guard let b = saveOrRevealButton, let panel else { return }
        let cached = History.isInCache(panel.url)
        let symbol = cached ? "square.and.arrow.down" : "folder"
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .bold))
        b.toolTip = cached ? "保存到截图文件夹（否则会随历史自动清理）" : "在 Finder 中显示"
    }
    @objc private func trashTapped() { panel?.trash() }
    @objc private func closeTapped() { panel?.closeWithoutDelete() }

    // MARK: 拖动 / 单击
    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        dragStarted = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint, !dragStarted, let panel else { return }
        let p = event.locationInWindow
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        dragStarted = true
        let item = NSDraggingItem(pasteboardWriter: panel.url as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        panel.pauseTimer()
        panel.alphaValue = 0
    }

    override func mouseUp(with event: NSEvent) {
        defer { downPoint = nil }
        if !dragStarted { panel?.edit() }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .generic] : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard let panel else { return }
        if operation.isEmpty {
            panel.alphaValue = 1
            panel.restartTimer()
        } else {
            panel.dismiss(slide: false) // 拖出去成功就收起，文件仍在保存目录
        }
    }
}

/// 铺满显示图片（不留边）：比例刚好时就是完整的图；太高的图显示顶部，太宽的图显示左边
final class FillImageView: NSView {
    private let image: NSImage
    init(image: NSImage) {
        self.image = image
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let iw = image.size.width, ih = image.size.height
        guard iw > 0, ih > 0, bounds.width > 0, bounds.height > 0 else { return }
        let viewAspect = bounds.width / bounds.height
        var src = NSRect(x: 0, y: 0, width: iw, height: ih)   // 图片坐标，原点在左下
        if iw / ih > viewAspect {
            src.size.width = ih * viewAspect                   // 取左边（文字从左开始）
        } else {
            src.size.height = iw / viewAspect
            src.origin.y = ih - src.height                     // 取顶部
        }
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: bounds, from: src, operation: .sourceOver, fraction: 1)
    }
}
