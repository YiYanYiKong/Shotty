import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

/// 滚动长截图（参考 iShot）：选区框留在屏幕上，旁边是实时长图预览，下方一条小工具栏。
/// 用户自己滚动页面；SCStream 持续推送框内画面（画面变了才推），后台队列拼接，预览增量追加。回车完成并复制，Esc 取消。
@MainActor
final class ScrollCaptureSession {
    static var current: ScrollCaptureSession?

    private let screen: NSScreen
    private let rect: CGRect                 // 屏幕内翻转坐标（点）
    private let scale: CGFloat
    private let engine = ScrollEngine()
    private var frameWindow: RegionFrameWindow!
    private var previewWindow: ScrollPreviewWindow!
    private var toolbar: ScrollToolbar!
    /// 长截图期间临时注册的回车 / Esc 全局键（不用把焦点从正在滚动的页面切走），结束即释放
    private var keys: [HotKey] = []
    private(set) var keysRegistered = false
    /// 自检用：把 Shotty 自己的窗口也截进去（正常使用时排除，免得截到框、预览和工具栏）
    var includeOwnWindows = false

    enum Finish { case copy, save, ocr }

    /// 开始；rect 为屏幕内翻转坐标
    static func start(screen: NSScreen, rect: CGRect, includeOwnWindows: Bool = false) async {
        current?.cancel()
        let s = ScrollCaptureSession(screen: screen, rect: rect)
        s.includeOwnWindows = includeOwnWindows
        current = s
        await s.begin()
    }

    private init(screen: NSScreen, rect: CGRect) {
        self.screen = screen
        self.rect = rect.integral
        self.scale = screen.backingScaleFactor
    }

    /// 屏幕内翻转坐标 → 全局 AppKit 坐标
    private var globalRect: NSRect {
        NSRect(x: screen.frame.minX + rect.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    private func begin() async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let display = content.displays.first(where: { $0.displayID == id }) else { cancel(); return }
        let me = includeOwnWindows ? [] : content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])

        let g = globalRect
        frameWindow = RegionFrameWindow(region: g, sizeText: "\(Int(rect.width)) × \(Int(rect.height))")
        frameWindow.orderFrontRegardless()
        toolbar = ScrollToolbar(session: self)
        toolbar.place(under: g, labelAbove: frameWindow.labelHeight, on: screen)
        toolbar.orderFrontRegardless()
        previewWindow = ScrollPreviewWindow(region: g, avoiding: toolbar.frame, on: screen)
        previewWindow.orderFrontRegardless()

        if let enter = HotKey(keyCode: kVK_Return, modifiers: 0, handler: { [weak self] in self?.finish(.copy) }) { keys.append(enter) }
        if let pad = HotKey(keyCode: kVK_ANSI_KeypadEnter, modifiers: 0, handler: { [weak self] in self?.finish(.copy) }) { keys.append(pad) }
        if let esc = HotKey(keyCode: kVK_Escape, modifiers: 0, handler: { [weak self] in self?.cancel() }) { keys.append(esc) }
        keysRegistered = keys.count == 3

        // 拼进新内容时在后台发快照，回主线程增量更新界面
        engine.onChange = { [weak self] snap in
            DispatchQueue.main.async { self?.apply(snap) }
        }
        do {
            try await engine.start(filter: filter, rect: rect, scale: scale)
        } catch {
            stop()
            let a = NSAlert()
            a.messageText = "长截图启动失败"
            a.informativeText = error.localizedDescription
            a.runModal()
        }
    }

    private func apply(_ snap: Stitcher.Snapshot) {
        guard ScrollCaptureSession.current === self else { return }
        frameWindow.setStitched(heightPoints: Int(CGFloat(snap.outputHeight) / scale))
        previewWindow.setWarning(snap.full ? "已到长度上限，按回车完成" :
                                    snap.gaps > 0 ? "有 \(snap.gaps) 处可能断开，滚慢一点" : nil)
        previewWindow.update(snap, scale: scale)
    }

    func finish(_ how: Finish) {
        let (result, gaps) = engine.finish()
        stop()
        guard let img = result else { Log.write("长截图：结束时还没有画面，没有输出"); return }
        if how == .ocr { OCRPanel.showRecognizing(image: img); return }
        let rep = NSBitmapImageRep(cgImage: img)
        rep.size = NSSize(width: CGFloat(img.width) / scale, height: CGFloat(img.height) / scale)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        var url = History.newCaptureURL()
        guard (try? data.write(to: url)) != nil else { NSSound.beep(); return }
        History.shared.add(url)
        if how == .save, let saved = History.shared.persist(url) { url = saved }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
        let note = how == .save ? "已保存到「\(Prefs.saveFolder.lastPathComponent)」" : (gaps > 0 ? "可能有 \(gaps) 处断开" : nil)
        ThumbnailManager.shared.show(url: url, note: note)
    }

    func cancel() { stop() }

    private func stop() {
        engine.stop()
        keys.removeAll()   // 释放回车 / Esc
        frameWindow?.orderOut(nil)
        previewWindow?.orderOut(nil)
        toolbar?.orderOut(nil)
        if ScrollCaptureSession.current === self { ScrollCaptureSession.current = nil }
    }

    /// 自检用
    var debugStitcher: Stitcher { engine.debugStitcher }
    var debugFrames: Int { engine.framesReceived }
    var debugWindows: [NSWindow] { [frameWindow, previewWindow, toolbar].compactMap { $0 } }
}

// MARK: - 后台引擎：SCStream 收帧 + 拼接（都在自己的串行队列上）

final class ScrollEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "shotty.scroll", qos: .userInteractive)
    private let stitcher = Stitcher()
    private var stream: SCStream?
    private var stopped = false
    private(set) var framesReceived = 0
    /// 拼进新内容后调用（在后台队列上）
    var onChange: ((Stitcher.Snapshot) -> Void)?

    func start(filter: SCContentFilter, rect: CGRect, scale: CGFloat) async throws {
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = rect
        cfg.width = Int(rect.width * scale)
        cfg.height = Int(rect.height * scale)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)   // 最多 30 帧 / 秒；画面没变不推
        cfg.queueDepth = 4
        cfg.showsCursor = false
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.capturesAudio = false
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        stream = s
        try await s.startCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !stopped, isNewFrame(sb), let img = Self.copyImage(sb) else { return }
        framesReceived += 1
        if stitcher.add(img) || framesReceived == 1 || stitcher.isFull { onChange?(stitcher.snapshot()) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {}

    /// 只处理「画面有变化」的帧（系统也会推空闲帧）
    private func isNewFrame(_ sb: CMSampleBuffer) -> Bool {
        guard let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = arr.first?[.status] as? Int, let st = SCFrameStatus(rawValue: raw) else { return false }
        return st == .complete
    }

    /// 像素缓冲会被系统回收复用，复制一份成独立的 CGImage
    private static func copyImage(_ sb: CMSampleBuffer) -> CGImage? {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        let data = Data(bytes: base, count: bpr * h) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bpr,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// 停止收帧，在拼接队列上合成最终结果（保证没有帧正在拼）
    func finish() -> (CGImage?, Int) {
        stopped = true
        stream?.stopCapture { _ in }
        return queue.sync { (stitcher.compose(), stitcher.gaps) }
    }

    func stop() {
        stopped = true
        stream?.stopCapture { _ in }
        stream = nil
    }

    var debugStitcher: Stitcher { queue.sync { stitcher } }
}

// MARK: - 选区框（实线 + 左上角尺寸标签），鼠标可穿透

final class RegionFrameWindow: NSWindow {
    let labelHeight: CGFloat = 24
    private let frameView: RegionFrameView

    init(region: NSRect, sizeText: String) {
        frameView = RegionFrameView(sizeText: sizeText, labelHeight: labelHeight)
        // 窗口比选区大一圈，上面留出标签
        let r = NSRect(x: region.minX - 2, y: region.minY - 2, width: region.width + 4, height: region.height + 4 + labelHeight)
        super.init(contentRect: r, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = true
        level = .statusBar
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = frameView
    }

    func setStitched(heightPoints: Int) { frameView.stitched = heightPoints }
}

private final class RegionFrameView: NSView {
    let sizeText: String
    let labelHeight: CGFloat
    var stitched = 0 { didSet { needsDisplay = true } }

    init(sizeText: String, labelHeight: CGFloat) {
        self.sizeText = sizeText
        self.labelHeight = labelHeight
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSRect(x: 1, y: 1, width: bounds.width - 2, height: bounds.height - labelHeight - 2)
        let p = NSBezierPath(rect: box)
        p.lineWidth = 2
        NSColor.controlAccentColor.setStroke()
        p.stroke()
        // 标签：选区尺寸 · 已拼接高度
        let text = stitched > 0 ? "\(sizeText)   已拼接 \(stitched)" : sizeText
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                                                    .foregroundColor: NSColor.white]
        let s = NSAttributedString(string: text, attributes: attrs)
        let sz = s.size()
        let pill = NSRect(x: 0, y: box.maxY + 1, width: sz.width + 16, height: labelHeight - 3)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).fill()
        s.draw(at: NSPoint(x: pill.minX + 8, y: pill.midY - sz.height / 2))
    }
}

// MARK: - 旁边的实时长图预览

final class ScrollPreviewWindow: NSPanel {
    private let content = CALayer()          // 所有片段图层的容器（y 向下）
    private var sliceLayers: [(img: CGImage, layer: CALayer, endRow: Int)] = []   // endRow：到这段为止累计多少像素行
    private let tailLayer = CALayer()        // 最后一帧还没拼的底部，每次替换
    private let bottomY: CGFloat     // 底部和选区底部对齐（AppKit 坐标），预览往上长
    private let maxH: CGFloat        // 往上最多长到屏幕顶部
    private let minH: CGFloat = 40
    private let warning = NSTextField(labelWithString: "")
    private let placeholder = NSTextField(labelWithString: "往下滚动页面\n拼好的长图会显示在这里")

    init(region: NSRect, avoiding toolbarFrame: NSRect, on screen: NSScreen) {
        let vf = screen.visibleFrame
        let gap: CGFloat = 14
        // 和选区 1:1：旁边放得下就一样宽（优先左边）；都放不下就用宽一点的那边，等比缩小
        let leftSpace = region.minX - gap - (vf.minX + 8)
        let rightSpace = (vf.maxX - 8) - (region.maxX + gap)
        let w: CGFloat, x: CGFloat
        if leftSpace >= region.width { w = region.width; x = region.minX - gap - w }
        else if rightSpace >= region.width { w = region.width; x = region.maxX + gap }
        else if leftSpace >= rightSpace { w = max(160, leftSpace); x = max(vf.minX + 8, region.minX - gap - w) }
        else { w = max(160, rightSpace); x = min(vf.maxX - 8 - w, region.maxX + gap) }
        // 底部和选区底部对齐：预览最下面就是框里现在的画面，之前拼好的往上长
        bottomY = max(region.minY, vf.minY + 8)
        maxH = max(160, vf.maxY - 8 - bottomY)
        let h = min(maxH, max(minH, region.height * w / region.width))
        let y = bottomY
        super.init(contentRect: NSRect(x: x, y: y, width: w, height: h),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSView()
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor.white.cgColor
        bg.layer?.cornerRadius = 6
        bg.layer?.masksToBounds = true
        bg.layer?.borderWidth = 0.5
        bg.layer?.borderColor = NSColor(white: 0, alpha: 0.2).cgColor
        contentView = bg
        content.isGeometryFlipped = true
        content.anchorPoint = .zero
        content.frame = CGRect(x: 0, y: 0, width: w, height: h)
        bg.layer?.addSublayer(content)
        tailLayer.contentsGravity = .resize
        content.addSublayer(tailLayer)
        placeholder.alignment = .center
        placeholder.textColor = .secondaryLabelColor
        placeholder.font = .systemFont(ofSize: 12)
        placeholder.sizeToFit()
        placeholder.frame.origin = NSPoint(x: (w - placeholder.frame.width) / 2, y: (h - placeholder.frame.height) / 2)
        bg.addSubview(placeholder)
        warning.font = .systemFont(ofSize: 11, weight: .medium)
        warning.textColor = .white
        warning.drawsBackground = true
        warning.backgroundColor = NSColor.systemOrange
        warning.alignment = .center
        warning.frame = NSRect(x: 0, y: h - 20, width: w, height: 20)
        warning.isHidden = true
        bg.addSubview(warning)
    }

    override var canBecomeKey: Bool { false }

    /// 增量更新：前面没变的片段图层保留，只追加新的 / 去掉退回的；底部那块每次替换。
    /// 窗口高度跟着内容长（顶部不动），超过屏幕后内容底部对齐，只露出最新部分
    func update(_ snap: Stitcher.Snapshot, scale: CGFloat) {
        guard snap.frameWidth > 0 else { return }
        placeholder.isHidden = true
        let k = frame.width / CGFloat(snap.frameWidth)   // 像素 → 预览里的点
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // 找到第一个不一样的片段，从那里往后重建
        var keep = 0
        while keep < sliceLayers.count, keep < snap.slices.count, sliceLayers[keep].img === snap.slices[keep] { keep += 1 }
        for item in sliceLayers[keep...] { item.layer.removeFromSuperlayer() }
        sliceLayers.removeSubrange(keep...)
        // 位置按累计行数算再对齐到屏幕像素，避免相邻图层之间出现淡淡的接缝
        func pos(_ rows: Int) -> CGFloat { (CGFloat(rows) * k * scale).rounded() / scale }
        var rows = sliceLayers.last?.endRow ?? 0
        for img in snap.slices[keep...] {
            let l = CALayer()
            l.contents = img
            l.contentsGravity = .resize
            l.frame = CGRect(x: 0, y: pos(rows), width: frame.width, height: pos(rows + img.height) - pos(rows))
            content.insertSublayer(l, below: tailLayer)
            rows += img.height
            sliceLayers.append((img, l, rows))
        }
        if let t = snap.tail {
            tailLayer.contents = t
            tailLayer.frame = CGRect(x: 0, y: pos(rows), width: frame.width, height: pos(rows + t.height) - pos(rows))
            tailLayer.isHidden = false
            rows += t.height
        } else {
            tailLayer.isHidden = true
        }
        let total = pos(rows)
        let h = min(maxH, max(minH, total))
        if abs(h - frame.height) > 0.5 {
            // 底部不动，往上长
            setFrame(NSRect(x: frame.minX, y: bottomY, width: frame.width, height: h), display: false)
            warning.frame = NSRect(x: 0, y: h - 20, width: frame.width, height: 20)   // 提示放顶部，不挡最新内容
            placeholder.frame.origin.y = (h - placeholder.frame.height) / 2
        }
        // 父图层原点在左下：内容底部始终贴窗口底部，和选区一一对应；超出窗口的是最早的内容，从顶部移出去
        content.frame = CGRect(x: 0, y: 0, width: frame.width, height: total)
        CATransaction.commit()
    }

    func setWarning(_ text: String?) {
        warning.stringValue = text ?? ""
        warning.isHidden = text == nil
    }
}

// MARK: - 选区下方的小工具栏：✕ · 识别文字 · 保存 · ✓ · ?

final class ScrollToolbar: NSPanel {
    private weak var session: ScrollCaptureSession?

    @MainActor
    init(session: ScrollCaptureSession) {
        self.session = session
        super.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSView()
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(white: 0.97, alpha: 0.98).cgColor
        bg.layer?.cornerRadius = 10
        bg.layer?.borderWidth = 0.5
        bg.layer?.borderColor = NSColor(white: 0, alpha: 0.2).cgColor
        bg.appearance = NSAppearance(named: .aqua)
        contentView = bg

        func button(_ symbol: String, _ tip: String, _ action: Selector, tint: NSColor = .labelColor) -> NSButton {
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!
                .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))!
            let b = NSButton(image: img, target: self, action: action)
            b.isBordered = false
            b.bezelStyle = .regularSquare
            b.contentTintColor = tint
            b.toolTip = tip
            b.widthAnchor.constraint(equalToConstant: 34).isActive = true
            b.heightAnchor.constraint(equalToConstant: 30).isActive = true
            return b
        }
        let row = NSStackView(views: [
            button("xmark", "取消（Esc）", #selector(cancelTapped), tint: .systemRed),
            button("text.viewfinder", "识别整张长图的文字", #selector(ocrTapped)),
            button("square.and.arrow.down", "保存到截图文件夹（也会复制）", #selector(saveTapped)),
            button("checkmark", "完成并复制（回车）", #selector(doneTapped), tint: .systemGreen),
        ])
        row.spacing = 4
        let help = button("questionmark.circle", "在框里往下滚动页面，Shotty 会自动拼接。\n回车：完成并复制　Esc：取消\n往回滚不会重复，滚太快可能断开", #selector(noop))
        help.contentTintColor = .secondaryLabelColor
        let all = NSStackView(views: [row, help])
        all.spacing = 10
        all.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 6)
        all.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(all)
        NSLayoutConstraint.activate([
            all.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            all.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            all.topAnchor.constraint(equalTo: bg.topAnchor),
            all.bottomAnchor.constraint(equalTo: bg.bottomAnchor),
        ])
        setContentSize(bg.fittingSize)
    }

    override var canBecomeKey: Bool { false }   // 不抢焦点

    /// 选区正下方、右对齐；下面放不下就放到标签上方
    func place(under r: NSRect, labelAbove: CGFloat, on screen: NSScreen) {
        let vf = screen.visibleFrame
        var x = r.maxX - frame.width
        x = min(max(vf.minX + 8, x), vf.maxX - frame.width - 8)
        var y = r.minY - 10 - frame.height
        if y < vf.minY + 4 { y = r.maxY + labelAbove + 8 }
        if y + frame.height > vf.maxY - 4 { y = r.minY + 10 }   // 上下都放不下：放框内底部
        setFrameOrigin(NSPoint(x: x, y: y))
    }

    @MainActor @objc private func cancelTapped() { session?.cancel() }
    @MainActor @objc private func ocrTapped() { session?.finish(.ocr) }
    @MainActor @objc private func saveTapped() { session?.finish(.save) }
    @MainActor @objc private func doneTapped() { session?.finish(.copy) }
    @objc private func noop() {}
}
