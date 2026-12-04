import AppKit
import ScreenCaptureKit

// MARK: - 控制器：冻结屏幕 → 选区 → 原地标注 → 完成

@MainActor
final class OverlayController {
    static var current: OverlayController?

    enum Mode { case capture, ocr }   // ocr：框选完直接识别文字，不进标注
    private var windows: [OverlayWindow] = []
    private var previousApp: NSRunningApplication?
    private(set) var mode: Mode = .capture
    private var scWindows: [SCWindow] = []   // 单击截窗口时，按 ID 找到要单独截的窗口

    /// 截下每块屏幕（不含 Shotty 自己的窗口），再盖上全屏选区界面
    static func start(mode: Mode = .capture) async {
        guard current == nil else { return }
        let prev = NSWorkspace.shared.frontmostApplication
        let windowList = Self.visibleWindows() // 必须在盖上选区窗口之前取

        let shots: [(NSScreen, CGImage)]
        let scWindows: [SCWindow]
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            scWindows = content.windows
            let me = content.applications.filter { $0.processID == getpid() }
            var result: [(NSScreen, CGImage)] = []
            for screen in NSScreen.screens {
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                      let display = content.displays.first(where: { $0.displayID == id }) else { continue }
                let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
                let cfg = SCStreamConfiguration()
                cfg.width = Int(screen.frame.width * screen.backingScaleFactor)
                cfg.height = Int(screen.frame.height * screen.backingScaleFactor)
                cfg.showsCursor = false
                cfg.captureResolution = .best
                let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                result.append((screen, img))
            }
            shots = result
        } catch {
            let a = NSAlert()
            a.messageText = "截图失败"
            a.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
            return
        }
        guard !shots.isEmpty else { return }
        let c = present(shots: shots, windowRects: windowList.map(\.rect), windowIDs: windowList.map(\.id), previousApp: prev)
        c.mode = mode
        c.scWindows = scWindows
    }

    /// 用已截好的屏幕图像盖上选区界面（自检时传入测试图）
    @discardableResult
    static func present(shots: [(NSScreen, CGImage)], windowRects: [CGRect], windowIDs: [CGWindowID] = [],
                        previousApp prev: NSRunningApplication?) -> OverlayController {
        let c = OverlayController()
        c.previousApp = prev
        current = c
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        for (screen, img) in shots {
            // CG 窗口坐标（主屏左上为原点）→ 这块屏幕内的翻转坐标
            let top = primaryH - screen.frame.maxY
            let local = windowRects.enumerated().compactMap { i, r -> ScreenWindow? in
                let lr = CGRect(x: r.minX - screen.frame.minX, y: r.minY - top, width: r.width, height: r.height)
                let clipped = lr.intersection(CGRect(origin: .zero, size: screen.frame.size))
                if clipped.isNull || clipped.width < 20 || clipped.height < 20 { return nil }
                return ScreenWindow(id: i < windowIDs.count ? windowIDs[i] : nil, rect: clipped, full: lr)
            }
            let w = OverlayWindow(screen: screen, image: img, windowRects: local, controller: c)
            c.windows.append(w)
        }
        NSApp.activate(ignoringOtherApps: true)
        for w in c.windows { w.makeKeyAndOrderFront(nil) }
        // 让鼠标所在屏幕的窗口成为 key
        if let w = c.windows.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) {
            w.makeKeyAndOrderFront(nil)
        }
        NSCursor.crosshair.set()
        return c
    }

    var overlayWindows: [OverlayWindow] { windows }

    /// 屏幕上的普通窗口（从前到后），CG 全局坐标
    private static func visibleWindows() -> [(id: CGWindowID, rect: CGRect)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let me = getpid()
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != me,
                  ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01,
                  let b = info[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b),
                  let id = info[kCGWindowNumber as String] as? CGWindowID else { return nil }
            return (id, r)
        }
    }

    /// 单独截某个窗口，替换冻结画面里那一块；then 在截完（或截不了）后调用
    func captureWindow(_ win: ScreenWindow, for view: OverlayView, then: (() -> Void)? = nil) {
        guard let id = win.id, let sc = scWindows.first(where: { $0.windowID == id }) else { then?(); return }
        let px = CGFloat(view.source.width) / view.imageSize.width
        let wantShadow = Prefs.windowShadow && win.rect == win.full   // 窗口有一部分在屏幕外时不做阴影版
        Task { @MainActor in
            let shot = await WindowShot.capture(sc, windowRect: win.full, scale: px, withShadow: wantShadow)
            guard OverlayController.current === self else { return }   // 选区已经关了
            if let shot { view.applyWindowShot(shot) }
            then?()
        }
    }

    /// 某块屏幕开始选区后，其他屏幕只保持变暗
    func didBeginSelection(in view: OverlayView) {
        for w in windows where w.overlay !== view { w.overlay.phase = .idle }
    }

    func cancel() { close() }

    /// 长截图：关掉选区（焦点还给原来的 app，好让用户滚动它），在选区位置开始滚动截取
    func startScroll(_ view: OverlayView) {
        guard view.selection.height >= 40, view.selection.width >= 40, let screen = view.window?.screen else { NSSound.beep(); return }
        let r = view.selection
        close()
        Task { @MainActor in await ScrollCaptureSession.start(screen: screen, rect: r) }
    }

    enum Finish { case done, pin, saveToFolder, ocr }

    func finish(_ view: OverlayView, _ action: Finish) {
        if action == .ocr {
            // 识别原始画面（不含标注），不保存文件
            let px = CGFloat(view.source.width) / view.imageSize.width
            let r = view.selection
            let crop = CGRect(x: r.minX * px, y: r.minY * px, width: r.width * px, height: r.height * px).integral
            let prev = previousApp
            close(restoreFocus: false)   // 焦点交给结果窗口，关窗时再还给原来的 app
            if let img = view.source.cropping(to: crop) { OCRPanel.showRecognizing(image: img, returnFocusTo: prev) }
            return
        }
        guard let data = view.exportPNG() else { Log.write("完成：导出失败，取消（\(action)）"); cancel(); return }
        // 记下选区在屏幕上的位置，之后钉图（直接钉或从缩略图钉）放回原处
        let screenRect = view.window.map { $0.convertToScreen(view.convert(view.selection, to: nil)) }
        close()
        // 默认存到 Shotty 缓存（跟着历史自动清理）；开了「自动保存到文件夹」则直接存到截图文件夹
        let url = History.newCaptureURL()
        guard (try? data.write(to: url)) != nil else { Log.write("完成：写文件失败 \(url.path)"); NSSound.beep(); return }
        Log.write("完成：\(action) \(url.lastPathComponent) \(data.count / 1024) KB 选区 \(view.selection.integral)")
        History.shared.add(url)
        if let screenRect { PinWindow.remember(rect: screenRect, for: url) }
        switch action {
        case .done:
            // ✓：只复制（文件在缓存里，供缩略图拖出和历史使用）
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(data, forType: .png)
            ThumbnailManager.shared.show(url: url)
        case .pin:
            PinWindow.pin(url: url)
        case .saveToFolder:
            // 下载图标 / ⌘S：保存到截图文件夹（不会被清理），也复制一份
            let final = History.shared.persist(url) ?? url
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(data, forType: .png)
            ThumbnailManager.shared.show(url: final, note: "已保存到「\(Prefs.saveFolder.lastPathComponent)」")
        case .ocr:
            break
        }
    }

    private func close(restoreFocus: Bool = true) {
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
        OverlayController.current = nil
        NSCursor.arrow.set()
        if restoreFocus { previousApp?.activate() }
    }
}

/// 选区里能识别的一个窗口（屏幕内翻转坐标）
struct ScreenWindow {
    let id: CGWindowID?   // 自检时为 nil（不能单独截）
    let rect: CGRect      // 裁到屏幕内的范围，用来高亮和做选区
    let full: CGRect      // 完整范围（可能超出屏幕），单独截出来的画面按它贴回去
}

// MARK: - 全屏窗口

final class OverlayWindow: NSWindow {
    let overlay: OverlayView

    @MainActor
    init(screen: NSScreen, image: CGImage, windowRects: [ScreenWindow], controller: OverlayController) {
        overlay = OverlayView(cgImage: image, size: screen.frame.size, windowRects: windowRects, controller: controller)
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = overlay
        initialFirstResponder = overlay
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - 选区视图

final class OverlayView: CanvasView {
    enum Phase { case choosing, dragging, editing, idle }
    var phase: Phase = .choosing { didSet { needsDisplay = true } }

    private let windows: [ScreenWindow]
    private var windowRects: [CGRect] { windows.map(\.rect) }
    private var clickedWindow: ScreenWindow?        // 单击选中的窗口
    private(set) var windowShot: WindowShot?
    private weak var controller: OverlayController?
    private var mouse: CGPoint = CGPoint(x: -100, y: -100)
    private var hoverRect: CGRect?
    private(set) var selection: CGRect = .zero
    private var downPoint: CGPoint?
    private var adjusting: (handle: Int, startSel: CGRect, startMouse: CGPoint)?  // handle -1 = 移动
    private var toolbar: OverlayToolbar?
    private let pixels: PixelReader
    private let px: CGFloat

    @MainActor
    init(cgImage: CGImage, size: CGSize, windowRects: [ScreenWindow], controller: OverlayController) {
        self.windows = windowRects
        self.controller = controller
        pixels = PixelReader(cgImage)
        px = CGFloat(cgImage.width) / size.width
        super.init(cgImage: cgImage, size: size)
        fitsToBounds = false
        tool = nil
        allowedRect = .zero
        onCommand = { [weak self] cmd in self?.command(cmd) }
        onSelectionChange = { [weak self] _ in
            self?.toolbar?.refresh()
            self?.positionToolbar()
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect) // 冻结的屏幕 + 标注（裁在选区内）

        let hole: CGRect? = switch phase {
        case .choosing: hoverRect
        case .dragging, .editing: selection.width > 0 ? selection : hoverRect
        case .idle: nil
        }
        let dim = NSBezierPath(rect: bounds)
        if let hole { dim.append(NSBezierPath(rect: hole)); dim.windingRule = .evenOdd }
        NSColor.black.withAlphaComponent(0.38).setFill()
        dim.fill()

        if let hole {
            // 1 点蓝线（和十字线、放大镜同色）+ 外面一圈淡白描边：深色背景、蓝色界面上也分得清
            let b = NSBezierPath(rect: hole.insetBy(dx: -0.5, dy: -0.5))
            b.lineWidth = 3
            NSColor.white.withAlphaComponent(0.5).setStroke()
            b.stroke()
            b.lineWidth = 1
            NSColor.systemBlue.setStroke()
            b.stroke()
            if phase != .choosing || hole != bounds { drawSizeLabel(hole) }
        }
        if phase == .editing { drawHandles() }
        if phase == .choosing || phase == .dragging {
            drawCrosshair()
            drawMagnifier()
        }
    }

    private func drawCrosshair() {
        guard bounds.contains(mouse) else { return }
        NSColor.systemBlue.withAlphaComponent(0.85).setStroke()
        let p = NSBezierPath()
        let x = floor(mouse.x) + 0.5, y = floor(mouse.y) + 0.5
        p.move(to: CGPoint(x: 0, y: y)); p.line(to: CGPoint(x: bounds.maxX, y: y))
        p.move(to: CGPoint(x: x, y: 0)); p.line(to: CGPoint(x: x, y: bounds.maxY))
        p.lineWidth = 1
        p.stroke()
    }

    private func drawSizeLabel(_ r: CGRect) {
        let text = "\(Int((r.width * px).rounded())) × \(Int((r.height * px).rounded()))"
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                                                    .foregroundColor: NSColor.white]
        let s = NSAttributedString(string: text, attributes: attrs)
        let sz = s.size()
        var o = CGPoint(x: r.minX, y: r.minY - sz.height - 8)
        if o.y < 2 { o.y = r.minY + 4; o.x += 4 }
        let bg = CGRect(x: o.x, y: o.y, width: sz.width + 12, height: sz.height + 4)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: bg, xRadius: 4, yRadius: 4).fill()
        s.draw(at: CGPoint(x: o.x + 6, y: o.y + 2))
    }

    private var handleRects: [CGRect] {
        let r = selection, s: CGFloat = 8
        let pts = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                   CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY),
                   CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
        return pts.map { CGRect(x: $0.x - s / 2, y: $0.y - s / 2, width: s, height: s) }
    }

    /// 调整大小的提示：四角 L 形折角 + 四边中点短横条，画在边框外侧不挡内容（拖动范围仍是 handleRects）
    private func drawHandles() {
        let r = selection.insetBy(dx: -1.5, dy: -1.5)
        let t: CGFloat = 3                                   // 线宽
        let arm = min(18, r.width / 3, r.height / 3)         // 折角臂长，选区很小时缩短
        let bar = min(20, r.width / 3, r.height / 3)         // 中点横条长度
        let p = NSBezierPath()
        p.lineWidth = t
        p.lineCapStyle = .square
        p.lineJoinStyle = .miter
        for (c, dx, dy) in [(CGPoint(x: r.minX, y: r.minY), 1.0, 1.0), (CGPoint(x: r.maxX, y: r.minY), -1.0, 1.0),
                            (CGPoint(x: r.maxX, y: r.maxY), -1.0, -1.0), (CGPoint(x: r.minX, y: r.maxY), 1.0, -1.0)] {
            p.move(to: CGPoint(x: c.x + dx * arm, y: c.y))
            p.line(to: c)
            p.line(to: CGPoint(x: c.x, y: c.y + dy * arm))
        }
        if r.width > 60 {
            p.move(to: CGPoint(x: r.midX - bar / 2, y: r.minY)); p.line(to: CGPoint(x: r.midX + bar / 2, y: r.minY))
            p.move(to: CGPoint(x: r.midX - bar / 2, y: r.maxY)); p.line(to: CGPoint(x: r.midX + bar / 2, y: r.maxY))
        }
        if r.height > 60 {
            p.move(to: CGPoint(x: r.minX, y: r.midY - bar / 2)); p.line(to: CGPoint(x: r.minX, y: r.midY + bar / 2))
            p.move(to: CGPoint(x: r.maxX, y: r.midY - bar / 2)); p.line(to: CGPoint(x: r.maxX, y: r.midY + bar / 2))
        }
        // 蓝边白底：先画粗一点的蓝色当边，再在中间画白色
        p.lineWidth = t + 2
        NSColor.systemBlue.setStroke()
        p.stroke()
        p.lineWidth = t
        NSColor.white.setStroke()
        p.stroke()
    }

    private func drawMagnifier() {
        guard bounds.contains(mouse) else { return }
        let n = 15, cell: CGFloat = 8
        let side = CGFloat(n) * cell
        let infoH: CGFloat = 58
        var origin = CGPoint(x: mouse.x + 20, y: mouse.y + 20)
        if origin.x + side > bounds.maxX - 4 { origin.x = mouse.x - 20 - side }
        if origin.y + side + infoH > bounds.maxY - 4 { origin.y = mouse.y - 20 - side - infoH }
        let box = CGRect(origin: origin, size: CGSize(width: side, height: side))

        let cx = Int(mouse.x * px), cy = Int(mouse.y * px)
        if let small = pixels.patch(centerX: cx, centerY: cy, size: n) {
            let g = NSGraphicsContext.current
            g?.imageInterpolation = .none
            NSImage(cgImage: small, size: box.size)
                .draw(in: box, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
            g?.imageInterpolation = .default
        }
        // 网格 + 中心十字带
        NSColor.white.withAlphaComponent(0.18).setStroke()
        let grid = NSBezierPath()
        for i in 1..<n {
            let o = CGFloat(i) * cell
            grid.move(to: CGPoint(x: box.minX + o, y: box.minY)); grid.line(to: CGPoint(x: box.minX + o, y: box.maxY))
            grid.move(to: CGPoint(x: box.minX, y: box.minY + o)); grid.line(to: CGPoint(x: box.maxX, y: box.minY + o))
        }
        grid.lineWidth = 0.5
        grid.stroke()
        let mid = CGFloat(n / 2) * cell
        NSColor.systemBlue.withAlphaComponent(0.35).setFill()
        CGRect(x: box.minX + mid, y: box.minY, width: cell, height: side).fill(using: .sourceOver)
        CGRect(x: box.minX, y: box.minY + mid, width: side, height: cell).fill(using: .sourceOver)
        NSColor.white.setStroke()
        NSBezierPath(rect: CGRect(x: box.minX + mid, y: box.minY + mid, width: cell, height: cell)).stroke()
        NSColor.systemBlue.setStroke()
        let border = NSBezierPath(rect: box)
        border.lineWidth = 2
        border.stroke()

        // 信息栏
        let info = CGRect(x: box.minX, y: box.maxY, width: side, height: infoH)
        NSColor.black.withAlphaComponent(0.78).setFill()
        info.fill()
        let (r, gr, b) = pixels.rgb(x: cx, y: cy)
        let lines = ["\(Int(mouse.x)), \(Int(mouse.y))",
                     "RGB \(r), \(gr), \(b)",
                     String(format: "#%02X%02X%02X  按 C 复制", r, gr, b)]
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                                                    .foregroundColor: NSColor.white]
        for (i, l) in lines.enumerated() {
            NSAttributedString(string: l, attributes: attrs).draw(at: CGPoint(x: info.minX + 8, y: info.minY + 4 + CGFloat(i) * 17))
        }
        NSColor(red: CGFloat(r) / 255, green: CGFloat(gr) / 255, blue: CGFloat(b) / 255, alpha: 1).setFill()
        let swatch = CGRect(x: info.maxX - 20, y: info.minY + 6, width: 12, height: 12)
        swatch.fill()
        NSColor.white.setStroke()
        NSBezierPath(rect: swatch).stroke()
    }

    // MARK: 鼠标

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    override func mouseMoved(with event: NSEvent) {
        mouse = point(event)
        switch phase {
        case .choosing:
            hoverRect = windowRects.first { $0.contains(mouse) } ?? bounds
            NSCursor.crosshair.set()
            needsDisplay = true
        case .editing:
            updateCursor()
        default: break
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if phase == .editing { updateCursor() } else { NSCursor.crosshair.set() }
    }

    private func updateCursor() {
        if tool != nil, selection.contains(mouse) { NSCursor.crosshair.set(); return }
        if let i = handleRects.firstIndex(where: { $0.insetBy(dx: -4, dy: -4).contains(mouse) }) {
            (i % 4 == 1 ? NSCursor.resizeUpDown : i % 4 == 3 ? NSCursor.resizeLeftRight : NSCursor.crosshair).set()
        } else if selection.contains(mouse) {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = point(event)
        mouse = p
        switch phase {
        case .choosing:
            downPoint = p
            phase = .dragging
            controller?.didBeginSelection(in: self)
        case .editing:
            window?.makeFirstResponder(self)
            // 点在已有标注上：选中 / 拖动 / 双击改文字（优先于调整选区）
            if selection.contains(p) || selectedMark != nil, beginMarkInteraction(event) { return }
            if event.clickCount == 2, selection.contains(p) { controller?.finish(self, .done); return }
            if tool != nil, selection.contains(p) { super.mouseDown(with: event); return }
            deselect()
            if let i = handleRects.firstIndex(where: { $0.insetBy(dx: -4, dy: -4).contains(p) }) {
                adjusting = (i, selection, p)
            } else if selection.contains(p) {
                adjusting = (-1, selection, p)
                NSCursor.closedHand.set()
            }
        default: break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        mouse = p
        switch phase {
        case .dragging:
            guard let d = downPoint else { return }
            if hypot(p.x - d.x, p.y - d.y) > 4 || selection.width > 0 {
                selection = CGRect(x: min(d.x, p.x), y: min(d.y, p.y), width: abs(p.x - d.x), height: abs(p.y - d.y))
                    .intersection(bounds)
            }
            needsDisplay = true
        case .editing:
            if let a = adjusting {
                selection = adjusted(a.startSel, handle: a.handle, dx: p.x - a.startMouse.x, dy: p.y - a.startMouse.y)
                allowedRect = selection
                positionToolbar()
                needsDisplay = true
            } else {
                super.mouseDragged(with: event)
            }
        default: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch phase {
        case .dragging:
            var win: ScreenWindow?
            if selection.width < 4 || selection.height < 4 {
                // 单击：截鼠标下的窗口（没有窗口就是整个屏幕）
                win = windows.first { $0.rect.contains(downPoint ?? mouse) }
                selection = win?.rect ?? hoverRect ?? bounds
            }
            clickedWindow = win
            if controller?.mode == .ocr {
                // 识别文字：等单独截好的干净窗口画面再识别
                if let win { phase = .idle; controller?.captureWindow(win, for: self) { [weak self] in
                    guard let self else { return }
                    self.controller?.finish(self, .ocr)
                } } else { controller?.finish(self, .ocr) }
            } else {
                enterEditing()
                if let win { controller?.captureWindow(win, for: self) }
            }
        case .editing:
            if adjusting != nil { adjusting = nil; updateCursor() } else { super.mouseUp(with: event) }
        default: break
        }
    }

    override func rightMouseDown(with event: NSEvent) { controller?.cancel() }

    private func adjusted(_ r: CGRect, handle: Int, dx: CGFloat, dy: CGFloat) -> CGRect {
        var minX = r.minX, minY = r.minY, maxX = r.maxX, maxY = r.maxY
        if handle == -1 {
            let ox = min(max(dx, -r.minX), bounds.maxX - r.maxX)
            let oy = min(max(dy, -r.minY), bounds.maxY - r.maxY)
            return r.offsetBy(dx: ox, dy: oy)
        }
        if [0, 6, 7].contains(handle) { minX += dx }
        if [2, 3, 4].contains(handle) { maxX += dx }
        if [0, 1, 2].contains(handle) { minY += dy }
        if [4, 5, 6].contains(handle) { maxY += dy }
        return CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
            .intersection(bounds)
    }

    private func enterEditing() {
        phase = .editing
        allowedRect = selection
        let tb = OverlayToolbar(overlay: self)
        addSubview(tb)
        toolbar = tb
        positionToolbar()
        window?.makeFirstResponder(self)
        updateCursor()
    }

    func positionToolbar() {
        guard let tb = toolbar else { return }
        let size = tb.fittingSize
        var x = selection.maxX - size.width
        x = min(max(8, x), bounds.maxX - size.width - 8)
        var y = selection.maxY + 8
        if y + size.height > bounds.maxY - 8 { y = selection.minY - 8 - size.height }
        if y < 8 { y = selection.maxY - size.height - 8 }
        tb.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// 单独截好的窗口画面贴进冻结画面（盖在上面的其他窗口就没了）
    func applyWindowShot(_ shot: WindowShot) {
        windowShot = shot
        let W = source.width, H = source.height
        let px = CGFloat(W) / imageSize.width
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: source.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: W, height: H))
        let r = shot.windowRect
        // CG 原点在左下
        ctx.draw(shot.clean, in: CGRect(x: r.minX * px, y: CGFloat(H) - r.maxY * px, width: r.width * px, height: r.height * px))
        if let img = ctx.makeImage() { replaceImage(img) }
    }

    /// 导出：单击截窗口、选区没动、带阴影版已截好时，导出带阴影的透明图；否则按选区导出
    func exportPNG() -> Data? {
        if let shot = windowShot, let sh = shot.shadowed, let win = clickedWindow,
           abs(selection.minX - win.rect.minX) < 0.5, abs(selection.minY - win.rect.minY) < 0.5,
           abs(selection.width - win.rect.width) < 0.5, abs(selection.height - win.rect.height) < 0.5 {
            let px = CGFloat(source.width) / imageSize.width
            let size = CGSize(width: CGFloat(sh.width) / px, height: CGFloat(sh.height) / px)
            let dx = shot.shadowWindowOrigin.x / px - shot.windowRect.minX
            let dy = shot.shadowWindowOrigin.y / px - shot.windowRect.minY
            let moved = marks.map { m -> Mark in
                var m = m
                m.points = m.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
                return m
            }
            return Renderer.renderPNG(source: sh, imageSize: size, marks: moved, crop: nil)
        }
        return Renderer.renderPNG(source: source, imageSize: imageSize, marks: marks, crop: selection)
    }

    /// 自检：模拟鼠标位置 / 直接选定范围
    func debugMove(to p: CGPoint) {
        mouse = p
        hoverRect = windowRects.first { $0.contains(p) } ?? bounds
        needsDisplay = true
    }
    func debugSelect(_ r: CGRect, tool t: Tool?) {
        selection = r
        if phase == .editing { allowedRect = r; positionToolbar(); needsDisplay = true } else { enterEditing() }
        if t != nil { selectTool(t) }
    }

    // MARK: 工具栏 / 键盘

    func selectTool(_ t: Tool?) {
        tool = (t == tool) ? nil : t
        toolbar?.refresh()
        positionToolbar()
        window?.makeFirstResponder(self)
    }

    func command(_ cmd: String) {
        switch cmd {
        case "copy", "done": controller?.finish(self, .done)
        case "pin": controller?.finish(self, .pin)
        case "ocr": controller?.finish(self, .ocr)
        case "scroll": controller?.startScroll(self)
        case "save": controller?.finish(self, .saveToFolder)
        case "close": controller?.cancel()
        case "undo": undo()
        case "style": toolbar?.refresh(); positionToolbar()
        default:
            if cmd.hasPrefix("tool:"), let raw = Int(cmd.dropFirst(5)) { selectTool(Tool(rawValue: raw)) }
        }
    }

    override func keyDown(with event: NSEvent) {
        if phase == .editing { super.keyDown(with: event); return }
        if event.keyCode == 53 { controller?.cancel(); return }               // Esc
        if event.charactersIgnoringModifiers?.lowercased() == "c" {           // 复制取色
            let (r, g, b) = pixels.rgb(x: Int(mouse.x * px), y: Int(mouse.y * px))
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(String(format: "#%02X%02X%02X", r, g, b), forType: .string)
            NSSound(named: "Tink")?.play()
            return
        }
        // 方向键微调鼠标位置，便于精确取点
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        var d = CGPoint.zero
        switch event.keyCode {
        case 123: d.x = -step
        case 124: d.x = step
        case 125: d.y = step
        case 126: d.y = -step
        default: return
        }
        if let w = window, let screen = w.screen {
            let cur = NSEvent.mouseLocation
            let target = CGPoint(x: cur.x + d.x, y: cur.y - d.y)
            let primaryH = NSScreen.screens.first?.frame.height ?? screen.frame.height
            CGWarpMouseCursorPosition(CGPoint(x: target.x, y: primaryH - target.y))
            mouse = CGPoint(x: mouse.x + d.x, y: mouse.y + d.y)
            if phase == .choosing { hoverRect = windowRects.first { $0.contains(mouse) } ?? bounds }
            needsDisplay = true
        }
    }
}

// MARK: - 像素读取（放大镜、取色）

final class PixelReader {
    private let data: UnsafeMutableRawPointer?
    private let bytesPerRow: Int
    let width: Int, height: Int
    private let ctx: CGContext?

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        data = ctx?.data
        bytesPerRow = ctx?.bytesPerRow ?? 0
    }

    /// (x, y) 为像素坐标，y 从上往下
    func rgb(x: Int, y: Int) -> (Int, Int, Int) {
        guard let data, x >= 0, y >= 0, x < width, y < height else { return (0, 0, 0) }
        let p = data.advanced(by: y * bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
        return (Int(p[0]), Int(p[1]), Int(p[2]))
    }

    /// 以 (centerX, centerY) 为中心取 size×size 像素的小图，越界部分为黑色
    func patch(centerX: Int, centerY: Int, size: Int) -> CGImage? {
        let half = size / 2
        guard let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.setFillColor(NSColor.black.cgColor)
        c.fill(CGRect(x: 0, y: 0, width: size, height: size))
        guard let data, let out = c.data else { return c.makeImage() }
        let obpr = c.bytesPerRow
        for row in 0..<size {
            let sy = centerY - half + row
            guard sy >= 0, sy < height else { continue }
            for col in 0..<size {
                let sx = centerX - half + col
                guard sx >= 0, sx < width else { continue }
                let s = data.advanced(by: sy * bytesPerRow + sx * 4).assumingMemoryBound(to: UInt32.self)
                out.advanced(by: row * obpr + col * 4).assumingMemoryBound(to: UInt32.self).pointee = s.pointee
            }
        }
        return c.makeImage()
    }
}

// MARK: - 选区下方的工具栏

final class OverlayToolbar: NSView {
    private weak var overlay: OverlayView?
    private var toolButtons: [Tool: NSButton] = [:]
    private var colorButtons: [NSButton] = []
    private var widthButtons: [NSButton] = []
    private var headButtons: [NSButton] = []      // 线条：直线 / 箭头 / 双箭头
    private var penButtons: [NSButton] = []       // 画笔：普通 / 荧光笔
    private var dashButton: NSButton!
    private var variantSeparator: NSView!
    private var styleRow: NSStackView!
    private static let colors: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .black, .white]
    private static let widths: [CGFloat] = [2, 4, 7]

    init(overlay: OverlayView) {
        self.overlay = overlay
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.97, alpha: 0.98).cgColor
        layer?.cornerRadius = 10
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor(white: 0, alpha: 0.2).cgColor
        appearance = NSAppearance(named: .aqua)

        var row1: [NSView] = []
        for t in Tool.allCases {
            let b = iconButton(t.symbol, t.name, #selector(toolTapped(_:)))
            b.tag = t.rawValue
            toolButtons[t] = b
            row1.append(b)
        }
        row1.append(separator())
        row1.append(iconButton("arrow.uturn.backward", "撤销 (⌘Z)", #selector(undoTapped)))
        row1.append(iconButton("text.viewfinder", "识别文字并复制", #selector(ocrTapped)))
        row1.append(iconButton("arrow.up.and.down.text.horizontal", "滚动长截图：开始后在框里往下滚动页面", #selector(scrollTapped)))
        row1.append(iconButton("pin", "钉在屏幕上", #selector(pinTapped)))
        row1.append(iconButton("square.and.arrow.down", "保存到截图文件夹 (⌘S)", #selector(saveTapped)))
        row1.append(separator())
        let cancel = iconButton("xmark", "取消 (Esc)", #selector(cancelTapped))
        cancel.contentTintColor = .systemRed
        row1.append(cancel)
        let done = iconButton("checkmark", "完成：复制 (回车 / 双击选区)", #selector(doneTapped))
        done.contentTintColor = .systemGreen
        row1.append(done)
        let r1 = NSStackView(views: row1)
        r1.spacing = 2

        var row2: [NSView] = []
        // 样式变体：只显示当前工具（或选中标注）对应的那组
        for h in ArrowHead.allCases {
            let b = iconButton(h.symbol, h.name, #selector(headTapped(_:)))
            b.tag = h.rawValue
            headButtons.append(b)
            row2.append(b)
        }
        for (i, (sym, tip)) in [("scribble", "普通画笔 (P)"), ("highlighter", "荧光笔 (H)")].enumerated() {
            let b = iconButton(sym, tip, #selector(penTapped(_:)))
            b.tag = i
            penButtons.append(b)
            row2.append(b)
        }
        dashButton = NSButton(image: Self.dashIcon, target: self, action: #selector(dashTapped))
        styleButton(dashButton)
        dashButton.contentTintColor = .labelColor
        dashButton.toolTip = "虚线"
        row2.append(dashButton)
        variantSeparator = separator()
        row2.append(variantSeparator)
        for (i, w) in Self.widths.enumerated() {
            let b = NSButton(image: Self.dot(diameter: 3 + w * 1.3, color: .darkGray), target: self, action: #selector(widthTapped(_:)))
            styleButton(b)
            b.tag = i
            b.toolTip = ["细", "中", "粗"][i]
            widthButtons.append(b)
            row2.append(b)
        }
        row2.append(separator())
        for (i, c) in Self.colors.enumerated() {
            let b = NSButton(image: Self.dot(diameter: 14, color: c), target: self, action: #selector(colorTapped(_:)))
            styleButton(b)
            b.tag = i
            colorButtons.append(b)
            row2.append(b)
        }
        styleRow = NSStackView(views: row2)
        styleRow.spacing = 2

        let col = NSStackView(views: [r1, styleRow])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 2
        col.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        col.translatesAutoresizingMaskIntoConstraints = false
        addSubview(col)
        NSLayoutConstraint.activate([
            col.leadingAnchor.constraint(equalTo: leadingAnchor),
            col.trailingAnchor.constraint(equalTo: trailingAnchor),
            col.topAnchor.constraint(equalTo: topAnchor),
            col.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) {}   // 点工具栏空白处不影响选区
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func mouseMoved(with event: NSEvent) { NSCursor.arrow.set() }

    private func styleButton(_ b: NSButton) {
        b.isBordered = false
        b.bezelStyle = .regularSquare
        b.wantsLayer = true
        b.layer?.cornerRadius = 6
        b.widthAnchor.constraint(equalToConstant: 30).isActive = true
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    private func iconButton(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))!
        let b = NSButton(image: img, target: self, action: action)
        styleButton(b)
        b.contentTintColor = .labelColor
        b.toolTip = tip
        return b
    }

    private func separator() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(white: 0, alpha: 0.15).cgColor
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return v
    }

    private static func dot(diameter: CGFloat, color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            let d = CGRect(x: r.midX - diameter / 2, y: r.midY - diameter / 2, width: diameter, height: diameter)
            color.setFill()
            NSBezierPath(ovalIn: d).fill()
            NSColor(white: 0, alpha: 0.25).setStroke()
            NSBezierPath(ovalIn: d).stroke()
            return true
        }
    }

    private static let dashIcon: NSImage = {
        let img = NSImage(size: NSSize(width: 18, height: 14), flipped: false) { r in
            let p = NSBezierPath()
            p.move(to: NSPoint(x: 1, y: r.midY)); p.line(to: NSPoint(x: r.maxX - 1, y: r.midY))
            p.lineWidth = 2
            p.setLineDash([4, 2.5], count: 2, phase: 0)
            NSColor.black.setStroke(); p.stroke()
            return true
        }
        img.isTemplate = true
        return img
    }()

    func refresh() {
        guard let o = overlay else { return }
        let st = o.shownStyle, t = o.styleTool
        func mark(_ b: NSButton, _ on: Bool) {
            b.layer?.backgroundColor = on ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor : nil
            b.contentTintColor = on ? .controlAccentColor : .labelColor
        }
        for b in headButtons { b.isHidden = t != .arrow; mark(b, st.head.rawValue == b.tag) }
        for b in penButtons { b.isHidden = t != .pen; mark(b, (b.tag == 1) == st.highlighter) }
        dashButton.isHidden = !(t?.supportsDash ?? false)
        mark(dashButton, st.dashed)
        variantSeparator.isHidden = !(t == .arrow || t == .pen || (t?.supportsDash ?? false))
        for (t, b) in toolButtons {
            let on = o.tool == t
            b.layer?.backgroundColor = on ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor : nil
            b.contentTintColor = on ? .controlAccentColor : .labelColor
        }
        let curColor = o.selectedMark?.color ?? o.color, curWidth = o.selectedMark?.width ?? o.width
        for (i, b) in colorButtons.enumerated() {
            b.layer?.backgroundColor = Self.colors[i] == curColor ? NSColor(white: 0, alpha: 0.12).cgColor : nil
        }
        for (i, b) in widthButtons.enumerated() {
            b.layer?.backgroundColor = Self.widths[i] == curWidth ? NSColor(white: 0, alpha: 0.12).cgColor : nil
        }
        styleRow.isHidden = o.tool == nil && o.selectedMark == nil   // 选中标注时也显示颜色和粗细
    }

    @objc private func toolTapped(_ b: NSButton) { overlay?.selectTool(Tool(rawValue: b.tag)) }
    @objc private func colorTapped(_ b: NSButton) { overlay?.applyColor(Self.colors[b.tag]); refresh() }
    @objc private func widthTapped(_ b: NSButton) { overlay?.applyWidth(Self.widths[b.tag]); refresh() }
    @objc private func headTapped(_ b: NSButton) {
        let h = ArrowHead(rawValue: b.tag) ?? .end
        overlay?.applyStyle { $0.head = h }; refresh()
    }
    @objc private func penTapped(_ b: NSButton) {
        let on = b.tag == 1
        overlay?.applyStyle { $0.highlighter = on }; refresh()
    }
    @objc private func dashTapped() {
        let on = !(overlay?.shownStyle.dashed ?? false)
        overlay?.applyStyle { $0.dashed = on }; refresh()
    }
    @objc private func undoTapped() { overlay?.command("undo") }
    @objc private func pinTapped() { overlay?.command("pin") }
    @objc private func ocrTapped() { overlay?.command("ocr") }
    @objc private func scrollTapped() { overlay?.command("scroll") }
    @objc private func saveTapped() { overlay?.command("save") }
    @objc private func cancelTapped() { overlay?.command("close") }
    @objc private func doneTapped() { overlay?.command("done") }
}
