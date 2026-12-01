import AppKit
import Carbon.HIToolbox
import ServiceManagement

enum Prefs {
    /// 自检用：临时指定截图文件夹，不改真实设置
    static var saveFolderOverride: URL?
    static var saveFolder: URL {
        get {
            if let o = saveFolderOverride { return o }
            if let p = UserDefaults.standard.string(forKey: "saveFolder") { return URL(fileURLWithPath: p) }
            return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Screenshots")
        }
        set { UserDefaults.standard.set(newValue.path, forKey: "saveFolder") }
    }
    /// 单击截窗口时导出带系统阴影的透明 PNG（默认关）
    static var windowShadow: Bool {
        get { UserDefaults.standard.object(forKey: "windowShadow") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "windowShadow") }
    }
    /// 截图后自动保存到截图文件夹（默认关：只存 Shotty 缓存，跟着历史清理）
    static var autoSave: Bool {
        get { UserDefaults.standard.object(forKey: "autoSave") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "autoSave") }
    }
    static var autoCopy: Bool {
        get { UserDefaults.standard.object(forKey: "autoCopy") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoCopy") }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 自检：--history-file 路径，用独立的历史文件，不动真实历史
        if let i = CommandLine.arguments.firstIndex(of: "--history-file"), i + 1 < CommandLine.arguments.count {
            History.fileURL = URL(fileURLWithPath: CommandLine.arguments[i + 1])
        }
        if let i = CommandLine.arguments.firstIndex(of: "--save-folder"), i + 1 < CommandLine.arguments.count {
            Prefs.saveFolderOverride = URL(fileURLWithPath: CommandLine.arguments[i + 1])
        }
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") }) {
            ShortcutAction.defaults = UserDefaults(suiteName: "io.github.yiyanyikong.shotty.selftest")!   // 自检不动真实设置
        }
        // 启动时就加载历史（会清理缓存里的孤儿文件）：不能等到第一次截图才加载，否则刚写好的截图会被当成孤儿删掉
        _ = History.shared
        setupMenu()
        // 全局快捷键（默认 ⌃⌥A 截图、⌃⌥O 识别文字、⌃⌥H 截图历史），可在「快捷键设置…」里改
        ShortcutCenter.shared.configure([
            .capture: { [weak self] in self?.capture() },
            .ocr: { [weak self] in self?.captureText() },
            .history: { HistoryWindowController.show() },
        ])
        // 调试：open Shotty.app --args --show 图片路径，跳过选区直接走"截完"流程
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest-overlay"), i + 1 < args.count {
            SelfTest.runOverlay(outDir: URL(fileURLWithPath: args[i + 1]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-ocr"), i + 2 < args.count {
            // 识别图片文字写到文件后退出
            let out = URL(fileURLWithPath: args[i + 2])
            OCR.recognize(fileURL: URL(fileURLWithPath: args[i + 1])) { r in
                var o = OCROptions(); o.englishPunct = true; o.skipJunk = true
                try? (r.text + "\n---\n" + r.paragraph + "\n---\n" + r.formatted(o) + "\n---\n" + r.languageLabel)
                    .write(to: out, atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
            return
        }
        if let i = args.firstIndex(of: "--selftest-history"), i + 2 < args.count {
            SelfTest.runHistory(imagesDir: URL(fileURLWithPath: args[i + 1]), outDir: URL(fileURLWithPath: args[i + 2]), delegate: self)
            return
        }
        if let i = args.firstIndex(of: "--selftest-editor"), i + 2 < args.count {
            SelfTest.runEditor(image: URL(fileURLWithPath: args[i + 1]), out: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-scroll"), i + 1 < args.count {
            SelfTest.runScroll(outDir: URL(fileURLWithPath: args[i + 1]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-stitch"), i + 1 < args.count {
            SelfTest.runStitch(outDir: URL(fileURLWithPath: args[i + 1]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-window"), i + 2 < args.count {
            SelfTest.runWindowShot(image: URL(fileURLWithPath: args[i + 1]), outDir: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-marks"), i + 2 < args.count {
            SelfTest.runMarks(image: URL(fileURLWithPath: args[i + 1]), outDir: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-cache"), i + 2 < args.count {
            SelfTest.runCache(sample: URL(fileURLWithPath: args[i + 1]), out: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-enter"), i + 2 < args.count {
            SelfTest.runOCREnter(image: URL(fileURLWithPath: args[i + 1]), out: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-firstshot"), i + 2 < args.count {
            SelfTest.runFirstShot(image: URL(fileURLWithPath: args[i + 1]), out: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-thumbflow"), i + 2 < args.count {
            SelfTest.runThumbFlow(image: URL(fileURLWithPath: args[i + 1]), out: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-pin"), i + 2 < args.count {
            SelfTest.runPin(image: URL(fileURLWithPath: args[i + 1]), outDir: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-crop"), i + 2 < args.count {
            SelfTest.runCrop(image: URL(fileURLWithPath: args[i + 1]), outDir: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-styles"), i + 1 < args.count {
            SelfTest.runStyles(outDir: URL(fileURLWithPath: args[i + 1]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-swipe"), i + 2 < args.count {
            SelfTest.runSwipe(image: URL(fileURLWithPath: args[i + 1]), out: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-shortcuts"), i + 1 < args.count {
            SelfTest.runShortcuts(outDir: URL(fileURLWithPath: args[i + 1]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-translate"), i + 2 < args.count {
            SelfTest.runTranslate(image: URL(fileURLWithPath: args[i + 1]), outDir: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--selftest-ocrpanel"), i + 2 < args.count {
            SelfTest.runOCRPanel(image: URL(fileURLWithPath: args[i + 1]), out: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--selftest"), i + 2 < args.count {
            SelfTest.run(image: URL(fileURLWithPath: args[i + 1]), outDir: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--show"), i + 1 < args.count {
            didCapture(URL(fileURLWithPath: args[i + 1]))
            return
        }
        // 启动时不请求权限，等第一次截图时再请求，避免每次启动都弹窗
    }

    private func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Shotty")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    // MARK: 截图

    @objc func capture() {
        // 长截图进行中再按一次快捷键 = 完成
        if let s = ScrollCaptureSession.current { s.finish(.copy); return }
        guard OverlayController.current == nil else { return }
        // 没权限时只能截到壁纸；先请求（会把 Shotty 加进系统设置的列表），授权后需重启 Shotty
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            return
        }
        // 自己的全屏选区：十字参考线、放大镜、单击截窗口 / 拖动截范围、选区内直接标注
        Task { @MainActor in await OverlayController.start() }
    }

    @objc func captureText() {
        guard OverlayController.current == nil else { return }
        guard CGPreflightScreenCaptureAccess() else { CGRequestScreenCaptureAccess(); return }
        Task { @MainActor in await OverlayController.start(mode: .ocr) }
    }

    func didCapture(_ url: URL) {
        if Prefs.autoCopy { Clipboard.copyFile(url) }
        ThumbnailManager.shared.show(url: url)
    }

    @objc private func openFolder() {
        try? FileManager.default.createDirectory(at: Prefs.saveFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Prefs.saveFolder)
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = Prefs.saveFolder
        panel.prompt = "选择"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let u = panel.url { Prefs.saveFolder = u }
    }

    @objc private func toggleAutoSave() { Prefs.autoSave.toggle() }
    @objc private func toggleWindowShadow() { Prefs.windowShadow.toggle() }

    @objc private func toggleLogin() {
        let s = SMAppService.mainApp
        do {
            if s.status == .enabled { try s.unregister() } else { try s.register() }
        } catch {
            let a = NSAlert()
            a.messageText = "设置开机启动失败"
            a.informativeText = error.localizedDescription
            a.runModal()
        }
    }

    @objc private func openEditorFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .image]
        panel.directoryURL = Prefs.saveFolder
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let u = panel.url { EditorWindowController.open(url: u) }
    }
}

extension AppDelegate {
    /// 「截图历史」子菜单：最近 8 张（带小图），点一下重新弹出到右下角
    func historyMenuItem() -> NSMenuItem {
        History.shared.prune()
        let item = NSMenuItem(title: "截图历史", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let recent = History.shared.items.prefix(8)
        if recent.isEmpty {
            let none = NSMenuItem(title: "还没有截图", action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        for h in recent {
            let mi = NSMenuItem(title: "\(h.timeLabel)   \(h.sizeLabel)", action: #selector(reopenHistory(_:)), keyEquivalent: "")
            mi.image = History.shared.menuIcon(for: h)
            mi.representedObject = h.path
            mi.target = self
            sub.addItem(mi)
        }
        sub.addItem(.separator())
        let all = NSMenuItem(title: "显示全部…", action: #selector(showHistory), keyEquivalent: "")
        ShortcutAction.history.shortcut?.apply(to: all)
        all.target = self
        sub.addItem(all)
        let clear = NSMenuItem(title: "清空历史记录…", action: #selector(clearHistory), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = !History.shared.items.isEmpty
        sub.addItem(clear)
        item.submenu = sub
        return item
    }

    @objc func reopenHistory(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        ShotActions.reopen(URL(fileURLWithPath: path))
    }

    @objc func showHistory() { HistoryWindowController.show() }

    @objc func clearHistory() {
        let a = NSAlert()
        a.messageText = "清空截图历史？"
        a.informativeText = "缓存里的截图会一起删除；已保存到截图文件夹的不受影响。"
        a.addButton(withTitle: "清空")
        a.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { History.shared.clear() }
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let shot = NSMenuItem(title: "截图", action: #selector(capture), keyEquivalent: "")
        ShortcutAction.capture.shortcut?.apply(to: shot)
        menu.addItem(shot)
        let text = NSMenuItem(title: "识别文字", action: #selector(captureText), keyEquivalent: "")
        ShortcutAction.ocr.shortcut?.apply(to: text)
        menu.addItem(text)
        menu.addItem(historyMenuItem())
        menu.addItem(NSMenuItem(title: "打开图片标注…", action: #selector(openEditorFromFile), keyEquivalent: ""))
        if !PinWindow.open.isEmpty {
            // 钉图：穿透后右键点不到，从这里恢复
            let pins = NSMenuItem(title: "钉图（\(PinWindow.open.count)）", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let restore = NSMenuItem(title: "恢复鼠标点击", action: #selector(restorePins), keyEquivalent: "")
            restore.target = self
            restore.isEnabled = PinWindow.anyClickThrough
            sub.addItem(restore)
            let closeAll = NSMenuItem(title: "关闭所有钉图", action: #selector(closeAllPins), keyEquivalent: "")
            closeAll.target = self
            sub.addItem(closeAll)
            pins.submenu = sub
            menu.addItem(pins)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "打开截图文件夹", action: #selector(openFolder), keyEquivalent: ""))
        let folder = NSMenuItem(title: "截图文件夹：\(Prefs.saveFolder.lastPathComponent)…", action: #selector(chooseFolder), keyEquivalent: "")
        menu.addItem(folder)
        let autoSave = NSMenuItem(title: "截图后自动保存到文件夹", action: #selector(toggleAutoSave), keyEquivalent: "")
        autoSave.state = Prefs.autoSave ? .on : .off
        autoSave.toolTip = "关：✓ 只复制，截图存在 Shotty 缓存里，随历史（100 条）自动清理；想留的用「保存」。开：每张都存进截图文件夹"
        menu.addItem(autoSave)
        let shadow = NSMenuItem(title: "窗口截图带阴影", action: #selector(toggleWindowShadow), keyEquivalent: "")
        shadow.state = Prefs.windowShadow ? .on : .off
        shadow.toolTip = "单击截窗口、没有调整选区时，导出带系统阴影的透明背景图"
        menu.addItem(shadow)
        menu.addItem(NSMenuItem(title: "快捷键设置…", action: #selector(showShortcuts), keyEquivalent: ""))
        let login = NSMenuItem(title: "开机启动", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        if !CGPreflightScreenCaptureAccess() {
            menu.addItem(.separator())
            let warn = NSMenuItem(title: "⚠️ 未获得屏幕录制权限（点此打开设置）", action: #selector(openPrivacy), keyEquivalent: "")
            menu.addItem(warn)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 Shotty", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
    }

    @objc private func showShortcuts() { ShortcutsWindowController.show() }
    @objc private func restorePins() { PinWindow.restoreAllClicks() }
    @objc private func closeAllPins() { PinWindow.closeAll() }

    @objc private func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
}

enum Clipboard {
    /// 以图片形式复制（和系统截图一样），粘到聊天、文档里直接是图
    static func copyFile(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
    }
}
