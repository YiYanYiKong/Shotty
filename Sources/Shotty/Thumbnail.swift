import AppKit

/// 管理右下角的悬浮缩略图：可叠放多个，新的在最下面
final class ThumbnailManager {
    static let shared = ThumbnailManager()
    private var panels: [ThumbnailPanel] = []
    /// 自检用
    var debugPanels: [ThumbnailPanel] { panels }

    func show(url: URL, note: String? = nil, retry: Int = 0) {
        guard let image = NSImage(contentsOf: url), image.size.width > 0 else {
            // 刚写完的文件偶尔读不到：稍等再试，最多 3 次
            Log.write("缩略图：读图失败 \(url.lastPathComponent) 第 \(retry + 1) 次")
            if retry < 3 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.show(url: url, note: note, retry: retry + 1) }
            }
            return
        }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let panel = ThumbnailPanel(url: url, image: image, screen: screen)
        panels.insert(panel, at: 0)
        layout(animated: true)
        panel.present()
        Log.write("缩略图：弹出 \(url.lastPathComponent) 位置 \(panel.homeOrigin) 尺寸 \(panel.frame.size) 共 \(panels.count) 张")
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
    var debugView: ThumbnailView { thumbView }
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
            self?.dismiss(slide: true, reason: "倒计时到")
        }
        thumbView?.startCountdown(Self.lifetime)
    }

    func pauseTimer() { timer?.invalidate(); timer = nil; thumbView?.stopCountdown() }

    func dismiss(slide: Bool, reason: String) {
        timer?.invalidate()
        guard isPresented else { return }
        Log.write("缩略图：收起 \(url.lastPathComponent)（\(reason)）")
        isPresented = false
        ThumbnailManager.shared.remove(self)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            if slide { animator().setFrame(NSRect(origin: NSPoint(x: targetScreen.visibleFrame.maxX + 10, y: frame.minY), size: frame.size), display: true) }
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in self?.orderOut(nil) })
    }

    // MARK: 按钮动作
    func edit() { dismiss(slide: false, reason: "进入标注"); EditorWindowController.open(url: url) }
    func copy() { Clipboard.copyFile(url); thumbView.flash("已复制") }
    func closeWithoutDelete() { dismiss(slide: true, reason: "点关闭") }
    func ocr() { OCRPanel.showRecognizing(fileURL: url) }
    func pin() { dismiss(slide: false, reason: "钉住"); PinWindow.pin(url: url) }
    func reveal() { NSWorkspace.shared.activateFileViewerSelecting([url]); dismiss(slide: false, reason: "在 Finder 中显示") }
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
        dismiss(slide: true, reason: "删除")
    }
}

/// 缩略图内容：单击进入标注；鼠标拖出去就是文件；悬停时角上出现 关闭 / 保存；右键菜单放其余功能；
/// 触控板双指往右扫 = 关闭，往左扫 = 保存
final class ThumbnailView: NSView, NSDraggingSource {
    private let image: NSImage
    private weak var panel: ThumbnailPanel?
    private var hoverLayer: NSView!       // 悬停遮罩 + 按钮
    private var hoverButtons: [NSButton] = []
    private var cornerButtons: [NSButton] = []
    private var saveOrRevealButton: NSButton?   // 左上、右上、左下、右下
    private var toast: NSView!
    private var toastLabel: NSTextField!
    private var toastIcon: NSImageView!
    private var hovering = false
    // 双指横扫
    private var swipeDX: CGFloat = 0, swipeDY: CGFloat = 0
    private enum SwipeAxis { case undecided, horizontal, ignored }
    private var swipeAxis: SwipeAxis = .undecided
    private var swipeActive = false   // 只认从缩略图上开始的手势（滑进来时正在滚动的不算）
    static let swipeThreshold: CGFloat = 40
    private let progress = CALayer()      // 底部倒计时细条
    private var downPoint: NSPoint?
    private var dragStarted = false
    private static let radius: CGFloat = 6
    /// 白边宽度（类似系统截图缩略图的相框）
    static let frameInset: CGFloat = 5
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
        iv.layer?.masksToBounds = true
        iv.layer?.borderWidth = 0.5                                          // 图片四周一圈细灰线，直角
        iv.layer?.borderColor = NSColor(white: 0, alpha: 0.28).cgColor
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
        // 角上按钮（坐标相对图片区）：左上关闭，右上保存 / 在 Finder 中显示
        let d: CGFloat = 22, inset: CGFloat = 6
        let xs = [inset, inner.width - inset - d], y = inner.height - inset - d   // 非翻转坐标
        for (i, b) in cornerButtons.enumerated() {
            b.frame = CGRect(x: xs[i], y: y, width: d, height: d)
        }
        toast.frame.origin = CGPoint(x: (bounds.width - toast.frame.width) / 2, y: (bounds.height - toast.frame.height) / 2)
    }

    // MARK: 外观

    private func buildHoverLayer() {
        // 不加遮罩，只是放按钮的透明层
        hoverLayer = NSView()
        hoverLayer.alphaValue = 0
        hoverLayer.autoresizingMask = [.width, .height]
        addSubview(hoverLayer)
        let close = circle("xmark", "关闭（文件保留）· 也可以双指往右扫", #selector(closeTapped))
        // 右上：还在缓存里时是「保存」，保存后变成「在 Finder 中显示」
        let save = circle("folder", "在 Finder 中显示", #selector(revealOrSaveTapped))
        saveOrRevealButton = save
        cornerButtons = [close, save]
        refreshSaveState()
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
        b.layer?.borderWidth = 0.5                                       // 白图上也看得清
        b.layer?.borderColor = NSColor(white: 0, alpha: 0.18).cgColor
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
        toastIcon = icon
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

    private func setToast(_ text: String, symbol: String, tint: NSColor) {
        toastLabel.stringValue = text
        toastIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        toastIcon.contentTintColor = tint
    }

    func flash(_ text: String) {
        setToast(text, symbol: "checkmark.circle.fill", tint: .systemGreen)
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
        hovering = true
        setHover(true)
        panel?.pauseTimer()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        if swipeActive { swipe(.ended, dx: 0, dy: 0) }   // 保险：扫到一半鼠标离开了，就按当前距离结束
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
    @objc private func saveTapped() { panel?.save() }
    @objc private func revealTapped() { panel?.reveal() }

    // MARK: 右键菜单

    override func rightMouseDown(with event: NSEvent) {
        guard let panel else { return }
        let m = NSMenu()
        func add(_ title: String, _ sel: Selector, _ symbol: String) {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            i.target = self
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            m.addItem(i)
        }
        add("复制", #selector(copyTapped), "doc.on.doc")
        add("标注", #selector(editTapped), "pencil.tip.crop.circle")
        add("识别文字", #selector(ocrTapped), "text.viewfinder")
        add("钉在屏幕上", #selector(pinTapped), "pin")
        m.addItem(.separator())
        if History.isInCache(panel.url) {
            add("保存到截图文件夹", #selector(saveTapped), "square.and.arrow.down")
        } else {
            add("在 Finder 中显示", #selector(revealTapped), "folder")
        }
        m.addItem(.separator())
        add("移到废纸篓", #selector(trashTapped), "trash")
        panel.pauseTimer()
        NSMenu.popUpContextMenu(m, with: event, for: self)   // 菜单关掉才返回
        if !hovering, panel.isPresented { panel.restartTimer() }
    }

    // MARK: 双指横扫：往右关闭，往左保存

    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return }   // 只认触控板，忽略惯性
        // 换算成手指方向：自然滚动时内容方向 = 手指方向
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        let dx = event.scrollingDeltaX * sign, dy = event.scrollingDeltaY * sign
        if event.phase.contains(.began) { swipe(.began, dx: 0, dy: 0) }
        if event.phase.contains(.changed) { swipe(.changed, dx: dx, dy: dy) }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { swipe(.ended, dx: 0, dy: 0) }
    }

    enum SwipeStep { case began, changed, ended }

    /// 自检也直接调这个
    func swipe(_ step: SwipeStep, dx: CGFloat, dy: CGFloat) {
        guard let panel, panel.isPresented else { return }
        switch step {
        case .began:
            swipeDX = 0; swipeDY = 0; swipeAxis = .undecided; swipeActive = true
        case .changed:
            guard swipeActive else { return }
            swipeDX += dx; swipeDY += dy
            if swipeAxis == .undecided, hypot(swipeDX, swipeDY) > 6 {
                swipeAxis = abs(swipeDX) > abs(swipeDY) ? .horizontal : .ignored
                if swipeAxis == .horizontal { panel.pauseTimer() }
            }
            guard swipeAxis == .horizontal else { return }
            // 往右跟手；往左带阻力，最多挪 50
            var offset = swipeDX > 0 ? swipeDX : max(-50, swipeDX * 0.5)
            // 卡片别挪出鼠标底下：滚动事件只发给鼠标下面的窗口，挪出去就收不到后续事件、卡在半路。
            // 是否触发看 swipeDX（实际扫的距离），不受这里限制
            let m = NSEvent.mouseLocation
            let home = NSRect(origin: panel.homeOrigin, size: panel.frame.size)
            if NSMouseInRect(m, home, false) {
                offset = min(offset, max(0, m.x - home.minX - 10))
                offset = max(offset, -max(0, home.maxX - m.x - 10))
            }
            panel.setFrameOrigin(NSPoint(x: panel.homeOrigin.x + offset, y: panel.homeOrigin.y))
            if swipeDX > Self.swipeThreshold {
                setToast("关闭", symbol: "xmark.circle.fill", tint: .secondaryLabelColor)
                toast.alphaValue = 1
            } else if swipeDX < -Self.swipeThreshold {
                let cached = History.isInCache(panel.url)
                setToast(cached ? "保存" : "已保存", symbol: cached ? "square.and.arrow.down.fill" : "checkmark.circle.fill",
                         tint: cached ? .controlAccentColor : .systemGreen)
                toast.alphaValue = 1
            } else {
                toast.alphaValue = 0
            }
        case .ended:
            defer { swipeActive = false }
            guard swipeActive, swipeAxis == .horizontal else { swipeAxis = .undecided; return }
            swipeAxis = .undecided
            toast.alphaValue = 0
            if swipeDX > Self.swipeThreshold {
                panel.dismiss(slide: true, reason: "双指往右扫")
                return
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1.2, 0.4, 1)
                panel.animator().setFrame(NSRect(origin: panel.homeOrigin, size: panel.frame.size), display: true)   // 窗口的 setFrameOrigin 不走动画
            }
            if swipeDX < -Self.swipeThreshold {
                if History.isInCache(panel.url) { panel.save() } else { flash("已保存过") }
            }
            if !hovering { panel.restartTimer() }
        }
    }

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
            panel.dismiss(slide: false, reason: "拖出成功") // 拖出去成功就收起，文件仍在保存目录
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
