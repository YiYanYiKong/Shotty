import AppKit
import ImageIO

// MARK: - 记录

struct HistoryItem: Codable, Equatable {
    var path: String
    var date: Date
    var pixelWidth: Int
    var pixelHeight: Int

    var url: URL { URL(fileURLWithPath: path) }
    /// 在 Shotty 缓存目录里（会被自动清理）；false 表示已保存到截图文件夹或别处
    var isCached: Bool { History.isInCache(url) }

    var timeLabel: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        let cal = Calendar.current
        if cal.isDateInToday(date) { f.dateFormat = "今天 HH:mm" }
        else if cal.isDateInYesterday(date) { f.dateFormat = "昨天 HH:mm" }
        else if cal.isDate(date, equalTo: Date(), toGranularity: .year) { f.dateFormat = "M月d日 HH:mm" }
        else { f.dateFormat = "yyyy年M月d日" }
        return f.string(from: date)
    }

    var sizeLabel: String { "\(pixelWidth) × \(pixelHeight)" }
}

/// 截图历史：只记路径和时间，存在 ~/Library/Application Support/Shotty/history.json，最多 100 条。
/// 截图默认存在缓存目录 Captures/，跟着历史一起清理；保存到截图文件夹的不会被清理。
final class History {
    static let shared = History()
    static var limit = 100   // 自检时会临时调小
    static let didChange = Notification.Name("ShottyHistoryDidChange")

    /// 自检时可以换成别的文件，避免弄乱真实历史
    static var fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shotty", isDirectory: true)
        return dir.appendingPathComponent("history.json")
    }()

    /// 截图缓存目录（和历史文件放在一起）
    static var cacheDir: URL { fileURL.deletingLastPathComponent().appendingPathComponent("Captures", isDirectory: true) }

    static func isInCache(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(cacheDir.standardizedFileURL.path + "/")
    }

    /// 新截图存到哪里：开了「截图后自动保存到文件夹」就是截图文件夹，否则是缓存
    static func newCaptureURL() -> URL {
        let dir = Prefs.autoSave ? Prefs.saveFolder : cacheDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return uniqueURL(dir.appendingPathComponent("截图 \(fmt.string(from: Date())).png"))
    }

    /// 同名时加「 2」「 3」…
    static func uniqueURL(_ url: URL) -> URL {
        var u = url, n = 2
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        while FileManager.default.fileExists(atPath: u.path) {
            u = url.deletingLastPathComponent().appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        return u
    }

    /// 只删缓存目录里的文件，截图文件夹里的永远不碰
    private static func deleteIfCached(_ path: String) {
        let u = URL(fileURLWithPath: path)
        if isInCache(u) { try? FileManager.default.removeItem(at: u) }
    }

    private(set) var items: [HistoryItem] = []
    private var thumbCache: [String: NSImage] = [:]

    private init() { load() }

    func load() {
        guard let data = try? Data(contentsOf: Self.fileURL),
              let list = try? JSONDecoder().decode([HistoryItem].self, from: data) else { items = []; return }
        items = list
        prune()
        cleanOrphans()
    }

    /// 缓存目录里没有历史记录对应的文件（比如历史被清空、程序中途退出）删掉。
    /// 最近 1 分钟内新建的不删：可能是刚写好、还没登记进历史的截图（启动后第一张截图曾因此被误删）
    func cleanOrphans() {
        let known = Set(items.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.cacheDir, includingPropertiesForKeys: [.creationDateKey])) ?? []
        let recent = Date().addingTimeInterval(-60)
        for f in files where !known.contains(f.standardizedFileURL.path) {
            if let c = (try? f.resourceValues(forKeys: [.creationDateKey]))?.creationDate, c > recent { continue }
            try? FileManager.default.removeItem(at: f)
        }
    }

    /// 去掉文件已经不在的记录
    @discardableResult
    func prune() -> Bool {
        let before = items.count
        items.removeAll { !FileManager.default.fileExists(atPath: $0.path) }
        if items.count != before { save(); return true }
        return false
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: Self.fileURL, options: .atomic) }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// 新截图或重新保存（标注后）：放到最前面，刷新缩略图
    func add(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: path) else { return }
        var w = 0, h = 0
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
            h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        }
        items.removeAll { $0.path == path }
        items.insert(HistoryItem(path: path, date: Date(), pixelWidth: w, pixelHeight: h), at: 0)
        if items.count > Self.limit {
            // 超出 100 条：最旧的记录去掉，它在缓存里的文件真正删除
            for old in items[Self.limit...] { Self.deleteIfCached(old.path) }
            items.removeLast(items.count - Self.limit)
        }
        thumbCache[path] = nil
        save()
    }

    /// 从历史中移除；缓存里的文件一起删掉
    func remove(_ url: URL) {
        let path = url.standardizedFileURL.path
        items.removeAll { $0.path == path }
        thumbCache = thumbCache.filter { !$0.key.hasPrefix(path + "#") }
        Self.deleteIfCached(path)
        save()
    }

    /// 清空历史；缓存里的截图一起删掉，已保存到文件夹的不受影响
    func clear() {
        for it in items { Self.deleteIfCached(it.path) }
        items.removeAll()
        thumbCache.removeAll()
        save()
        cleanOrphans()
    }

    /// 把缓存里的截图搬到截图文件夹（不再被清理），历史记录跟着指向新位置。返回新位置
    @discardableResult
    func persist(_ url: URL) -> URL? {
        guard Self.isInCache(url) else { return url }   // 已经不在缓存里，不用搬
        let folder = Prefs.saveFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = Self.uniqueURL(folder.appendingPathComponent(url.lastPathComponent))
        let old = url.standardizedFileURL.path   // 必须在搬走前算：文件不在了，规范化结果会不同（如 /private/tmp）
        do { try FileManager.default.moveItem(at: url, to: dest) } catch { return nil }
        if let i = items.firstIndex(where: { $0.path == old }) { items[i].path = dest.standardizedFileURL.path }
        thumbCache = thumbCache.filter { !$0.key.hasPrefix(old + "#") }
        save()
        return dest
    }

    /// 缩小版图片（只解码需要的尺寸，不把整张截图读进内存）
    func thumbnail(for item: HistoryItem, maxPixel: Int = 400) -> NSImage? {
        let key = "\(item.path)#\(maxPixel)"
        if let img = thumbCache[key] { return img }
        guard let src = CGImageSourceCreateWithURL(item.url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
        thumbCache[key] = img
        return img
    }

    /// 菜单里用的小图：固定 48×32，图片居中缩放
    func menuIcon(for item: HistoryItem) -> NSImage? {
        guard let t = thumbnail(for: item, maxPixel: 120) else { return nil }
        let box = NSSize(width: 48, height: 32)
        return NSImage(size: box, flipped: false) { r in
            let s = min(r.width / t.size.width, r.height / t.size.height)
            let sz = NSSize(width: t.size.width * s, height: t.size.height * s)
            let rect = NSRect(x: (r.width - sz.width) / 2, y: (r.height - sz.height) / 2, width: sz.width, height: sz.height)
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).addClip()
            t.draw(in: rect)
            return true
        }
    }
}

// MARK: - 对单张历史截图的操作（窗口右键菜单、菜单栏共用）

enum ShotActions {
    static func reopen(_ url: URL) { ThumbnailManager.shared.show(url: url) }
    static func copy(_ url: URL) { Clipboard.copyFile(url) }
    static func edit(_ url: URL) { EditorWindowController.open(url: url) }
    static func ocr(_ url: URL) { OCRPanel.showRecognizing(fileURL: url) }
    static func pin(_ url: URL) { PinWindow.pin(url: url) }
    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    /// 保存到截图文件夹（从缓存搬过去），返回新位置
    @discardableResult
    static func save(_ url: URL) -> URL? { History.shared.persist(url) }
    static func trash(_ url: URL) {
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        History.shared.remove(url)
    }
}

// MARK: - 历史窗口

final class HistoryWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: HistoryWindowController?
    private let grid = HistoryGridView()
    private let countLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(labelWithString: "还没有截图\n按 ⌃⌥A 截一张试试")

    static func show() {
        if shared == nil { shared = HistoryWindowController() }
        History.shared.prune()
        shared?.reload()
        NSApp.activate(ignoringOtherApps: true)
        shared?.showWindow(nil)
        shared?.window?.makeKeyAndOrderFront(nil)
    }

    /// 自检用
    static var debugWindow: NSWindow? { shared?.window }

    init() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 540),
                           styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.title = "截图历史"
        win.titleVisibility = .hidden          // 标题由窗口里的标题行显示，避免叠两层
        win.titlebarAppearsTransparent = true
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 420, height: 300)
        win.center()
        win.setFrameAutosaveName("ShottyHistory")
        super.init(window: win)
        win.delegate = self
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: History.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        guard let content = window?.contentView else { return }
        let bg = NSVisualEffectView()
        bg.material = .windowBackground
        bg.blendingMode = .behindWindow
        bg.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bg)

        let title = NSTextField(labelWithString: "截图历史")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor
        let folder = NSButton(title: "打开文件夹", image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil)!,
                              target: self, action: #selector(openFolder))
        folder.imagePosition = .imageLeading
        folder.controlSize = .small
        folder.bezelStyle = .push
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [title, countLabel, spacer, folder])
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(header)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = grid
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scroll)
        grid.autoresizingMask = [.width]

        emptyLabel.alignment = .center
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            bg.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bg.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bg.topAnchor.constraint(equalTo: content.topAnchor),
            bg.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 80),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            header.heightAnchor.constraint(equalToConstant: 24),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
    }

    @objc func reload() {
        let items = History.shared.items
        countLabel.stringValue = items.isEmpty ? "" : "\(items.count) 张"
        emptyLabel.isHidden = !items.isEmpty
        grid.items = items
    }

    @objc private func openFolder() {
        try? FileManager.default.createDirectory(at: Prefs.saveFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Prefs.saveFolder)
    }
}

/// 网格：按窗口宽度自动排列的卡片
final class HistoryGridView: NSView {
    var items: [HistoryItem] = [] { didSet { rebuild() } }
    private var tiles: [HistoryTile] = []
    private let tileSize = NSSize(width: 168, height: 140)
    private let gap: CGFloat = 14
    private let pad: CGFloat = 16

    override var isFlipped: Bool { true }

    private func rebuild() {
        tiles.forEach { $0.removeFromSuperview() }
        tiles = items.map { HistoryTile(item: $0) }
        tiles.forEach(addSubview)
        needsLayout = true
        layoutTiles()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { layoutTiles() }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        postsFrameChangedNotifications = true
        if let clip = superview {
            clip.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(clipChanged), name: NSView.frameDidChangeNotification, object: clip)
        }
    }

    @objc private func clipChanged() { layoutTiles() }

    private func layoutTiles() {
        let width = superview?.bounds.width ?? bounds.width
        let cols = max(1, Int((width - pad * 2 + gap) / (tileSize.width + gap)))
        // 卡片在一行里居中
        let used = CGFloat(cols) * tileSize.width + CGFloat(cols - 1) * gap
        let left = max(pad, (width - used) / 2)
        for (i, t) in tiles.enumerated() {
            let r = i / cols, c = i % cols
            t.frame = NSRect(x: left + CGFloat(c) * (tileSize.width + gap), y: pad + CGFloat(r) * (tileSize.height + gap),
                             width: tileSize.width, height: tileSize.height)
        }
        let rows = (tiles.count + cols - 1) / cols
        let h = max(superview?.bounds.height ?? 0, pad * 2 + CGFloat(rows) * (tileSize.height + gap))
        if frame.size != NSSize(width: width, height: h) { setFrameSize(NSSize(width: width, height: h)) }
    }
}

/// 单张卡片：缩略图 + 时间、尺寸；双击重新弹出到右下角，可拖出文件，右键有更多操作
final class HistoryTile: NSView, NSDraggingSource {
    let item: HistoryItem
    private let imageBox = NSView()
    private let imageView = NSImageView()
    private var hovering = false { didSet { updateLook() } }
    private var downPoint: NSPoint?

    init(item: HistoryItem) {
        self.item = item
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10

        imageBox.wantsLayer = true
        imageBox.layer?.cornerRadius = 7
        imageBox.layer?.masksToBounds = true
        imageBox.layer?.backgroundColor = NSColor(white: 0.5, alpha: 0.12).cgColor
        imageBox.layer?.borderWidth = 0.5
        imageBox.layer?.borderColor = NSColor.separatorColor.cgColor
        imageView.image = History.shared.thumbnail(for: item)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.unregisterDraggedTypes()
        imageBox.addSubview(imageView)
        addSubview(imageBox)

        let time = NSTextField(labelWithString: item.timeLabel + (item.isCached ? "" : "  ✓ 已保存"))
        time.font = .systemFont(ofSize: 12, weight: .medium)
        let size = NSTextField(labelWithString: item.sizeLabel)
        size.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        size.textColor = .secondaryLabelColor
        for v in [time, size] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        imageBox.translatesAutoresizingMaskIntoConstraints = false
        imageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            imageBox.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            imageBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            imageBox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            imageBox.heightAnchor.constraint(equalToConstant: 98),
            imageView.leadingAnchor.constraint(equalTo: imageBox.leadingAnchor, constant: 4),
            imageView.trailingAnchor.constraint(equalTo: imageBox.trailingAnchor, constant: -4),
            imageView.topAnchor.constraint(equalTo: imageBox.topAnchor, constant: 4),
            imageView.bottomAnchor.constraint(equalTo: imageBox.bottomAnchor, constant: -4),
            time.topAnchor.constraint(equalTo: imageBox.bottomAnchor, constant: 6),
            time.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            size.centerYAnchor.constraint(equalTo: time.centerYAnchor),
            size.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        toolTip = "双击：重新弹出到右下角\n拖动：拖出文件\n右键：更多操作"
            + (item.isCached ? "\n\n在缓存里，超过 100 条会被自动清理；右键「保存到截图文件夹」可以留下" : "\n\n已保存在：\(item.url.deletingLastPathComponent().path)")
        updateLook()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateLook() {
        layer?.backgroundColor = hovering ? NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor : nil
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        if event.clickCount == 2 { ShotActions.reopen(item.url); downPoint = nil }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint else { return }
        let p = event.locationInWindow
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        downPoint = nil
        let di = NSDraggingItem(pasteboardWriter: item.url as NSURL)
        di.setDraggingFrame(imageBox.frame, contents: imageView.image)
        beginDraggingSession(with: [di], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .generic]
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        func add(_ title: String, _ symbol: String, _ action: Selector) {
            let mi = NSMenuItem(title: title, action: action, keyEquivalent: "")
            mi.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            mi.target = self
            m.addItem(mi)
        }
        add("重新弹出到右下角", "rectangle.bottomhalf.inset.filled", #selector(reopen))
        add("复制", "doc.on.doc", #selector(copyIt))
        add("标注", "pencil", #selector(edit))
        add("识别文字", "text.viewfinder", #selector(ocr))
        add("钉在屏幕上", "pin", #selector(pin))
        m.addItem(.separator())
        if item.isCached { add("保存到截图文件夹", "square.and.arrow.down", #selector(saveIt)) }
        add("在 Finder 中显示", "folder", #selector(reveal))
        add("从历史中移除", "minus.circle", #selector(forget))
        add("移到废纸篓", "trash", #selector(trash))
        return m
    }

    @objc private func reopen() { ShotActions.reopen(item.url) }
    @objc private func copyIt() { ShotActions.copy(item.url) }
    @objc private func edit() { ShotActions.edit(item.url) }
    @objc private func ocr() { ShotActions.ocr(item.url) }
    @objc private func pin() { ShotActions.pin(item.url) }
    @objc private func reveal() { ShotActions.reveal(item.url) }
    @objc private func saveIt() { ShotActions.save(item.url) }
    @objc private func forget() { History.shared.remove(item.url) }
    @objc private func trash() { ShotActions.trash(item.url) }
}
