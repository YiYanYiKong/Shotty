import Carbon.HIToolbox
import AppKit
import ScreenCaptureKit

/// 开发自检：open Shotty.app --args --selftest 图片 输出目录
/// 把缩略图和编辑器窗口各渲染成一张 PNG，用来在没有屏幕录制权限时检查布局。
enum SelfTest {
    static func run(image: URL, outDir: URL) {
        ThumbnailManager.shared.show(url: image)
        EditorWindowController.open(url: image)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            for (i, w) in NSApp.windows.enumerated() where w.isVisible {
                guard let v = w.contentView ?? nil else { continue }
                // 缩略图：模拟鼠标悬停，显示按钮
                if let tv = v as? ThumbnailView {
                    // 先存一张普通状态，再切到悬停状态
                    if let r0 = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                        v.cacheDisplay(in: v.bounds, to: r0)
                        try? r0.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent("thumb-normal.png"))
                    }
                    tv.debugShowHover()
                }
                if let canvas = findCanvas(v) {
                    canvas.marks = [
                        Mark(tool: .arrow, color: .systemRed, width: 4, points: [CGPoint(x: 30, y: 230), CGPoint(x: 120, y: 160)]),
                        Mark(tool: .counter, color: .systemBlue, width: 4, points: [CGPoint(x: 360, y: 200)], number: 3),
                    ]
                }
                v.layoutSubtreeIfNeeded()
                guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: rep)
                let name = "\(i)-\(type(of: w))-\(Int(w.frame.width))x\(Int(w.frame.height))@\(Int(w.frame.minX)),\(Int(w.frame.minY)).png"
                try? rep.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent(name))
            }
            NSApp.terminate(nil)
        }
    }

    /// 全屏选区自检：用合成的"假屏幕"，不截真实屏幕
    @MainActor
    static func runOverlay(outDir: URL) {
        let screen = NSScreen.main!
        let size = screen.frame.size, scale = screen.backingScaleFactor
        let pw = Int(size.width * scale), ph = Int(size.height * scale)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        // 两个假窗口（CG 坐标，左上原点）
        let win1 = CGRect(x: 120, y: 140, width: 620, height: 420)
        let win2 = CGRect(x: 820, y: 260, width: 560, height: 380)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGradient(starting: .systemTeal, ending: .systemIndigo)!.draw(in: NSRect(origin: .zero, size: size), angle: 60)
        for (i, w) in [win1, win2].enumerated() {
            let r = NSRect(x: w.minX, y: size.height - w.maxY, width: w.width, height: w.height)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
            NSAttributedString(string: "窗口 \(i + 1)  Window \(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 26, weight: .semibold)])
                .draw(at: NSPoint(x: r.minX + 30, y: r.maxY - 60))
        }
        NSGraphicsContext.restoreGraphicsState()
        let c = OverlayController.present(shots: [(screen, rep.cgImage!)], windowRects: [win1, win2], previousApp: nil)
        let view = c.overlayWindows[0].overlay
        let primaryTop = (NSScreen.screens.first?.frame.height ?? size.height) - screen.frame.maxY
        func snap(_ name: String) {
            view.layoutSubtreeIfNeeded()
            view.display()
            if let r = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent(name))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            view.debugMove(to: CGPoint(x: 400, y: 330 - primaryTop))
            snap("overlay-1-choosing.png")
            view.debugSelect(CGRect(x: 820, y: 260 - primaryTop, width: 560, height: 380), tool: .arrow)
            view.marks = [
                Mark(tool: .arrow, color: .systemRed, width: 4, points: [CGPoint(x: 900, y: 560), CGPoint(x: 1050, y: 420)]),
                Mark(tool: .rect, color: .systemRed, width: 4, points: [CGPoint(x: 840, y: 290), CGPoint(x: 1160, y: 340)]),
                Mark(tool: .counter, color: .systemBlue, width: 4, points: [CGPoint(x: 1250, y: 450)], number: 1),
            ]
            snap("overlay-2-editing.png")
            if let d = Renderer.renderPNG(source: view.source, imageSize: view.imageSize, marks: view.marks, crop: view.selection) {
                try? d.write(to: outDir.appendingPathComponent("overlay-3-result.png"))
            }
            c.cancel()
            NSApp.terminate(nil)
        }
    }

    /// 识别结果窗口自检：识别图片后用 ScreenCaptureKit 只截这个窗口（不含屏幕其他内容）
    @MainActor
    static func runOCRPanel(image: URL, out: URL) {
        OCRPanel.showRecognizing(fileURL: image)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            guard let p = OCRPanel.debugLast else { NSApp.terminate(nil); return }
            let wid = CGWindowID(p.windowNumber)
            Task { @MainActor in
                if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                   let w = content.windows.first(where: { $0.windowID == wid }) {
                    let cfg = SCStreamConfiguration()
                    cfg.width = Int(p.frame.width * 2)
                    cfg.height = Int(p.frame.height * 2)
                    cfg.ignoreShadowsSingleWindow = true
                    if let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg) {
                        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: out)
                    }
                }
                NSApp.terminate(nil)
            }
        }
    }

    /// 标注样式自检：把直线 / 箭头 / 双箭头 / 虚线 / 荧光笔画到一张白底文字图上导出；再渲染编辑器工具栏在不同工具下的样子
    @MainActor
    static func runStyles(outDir: URL) {
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let size = CGSize(width: 520, height: 360)
        let bg = NSImage(size: size, flipped: true) { r in
            NSColor.white.setFill(); r.fill()
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.black]
            NSAttributedString(string: "荧光笔叠在这行文字上 Highlight me", attributes: a).draw(at: NSPoint(x: 20, y: 290))
            return true
        }
        var r = CGRect(origin: .zero, size: size)
        let cg = bg.cgImage(forProposedRect: &r, context: nil, hints: nil)!
        func line(_ y: CGFloat, _ head: ArrowHead, dashed: Bool, color: NSColor = .systemRed) -> Mark {
            Mark(tool: .arrow, color: color, width: 4, points: [CGPoint(x: 30, y: y), CGPoint(x: 230, y: y - 20)],
                 style: MarkStyle(dashed: dashed, head: head))
        }
        var marks = [
            line(40, .none, dashed: false), line(90, .end, dashed: false), line(140, .both, dashed: false),
            line(190, .end, dashed: true, color: .systemBlue), line(240, .none, dashed: true, color: .systemBlue),
            Mark(tool: .rect, color: .systemGreen, width: 4, points: [CGPoint(x: 280, y: 20), CGPoint(x: 490, y: 110)],
                 style: MarkStyle(dashed: true)),
            Mark(tool: .ellipse, color: .systemOrange, width: 2, points: [CGPoint(x: 290, y: 140), CGPoint(x: 480, y: 250)],
                 style: MarkStyle(dashed: true)),
        ]
        var hl = Mark(tool: .pen, color: .systemYellow, width: 4, points: [], style: MarkStyle(highlighter: true))
        hl.points = stride(from: 20.0, through: 380.0, by: 10).map { CGPoint(x: $0, y: 304) }
        marks.append(hl)
        var pen = Mark(tool: .pen, color: .systemRed, width: 2, points: [])
        pen.points = stride(from: 0.0, through: 6.28, by: 0.2).map { CGPoint(x: 440 + cos($0) * 30, y: 310 + sin($0) * 20) }
        marks.append(pen)
        if let d = Renderer.renderPNG(source: cg, imageSize: size, marks: marks) {
            try? d.write(to: outDir.appendingPathComponent("styles.png"))
        }
        // 编辑器工具栏：线条（按 L 变直线）、画笔（按 H 变荧光笔）、矩形
        let tmp = outDir.appendingPathComponent("bg.png")
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: tmp)
        EditorWindowController.open(url: tmp)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.delegate is EditorWindowController }),
                  let c = w.delegate as? EditorWindowController, let v = w.contentView else { NSApp.terminate(nil); return }
            func snap(_ name: String) {
                v.layoutSubtreeIfNeeded()
                let bar = NSRect(x: 0, y: v.bounds.height - 44, width: v.bounds.width, height: 44)
                if let rep = v.bitmapImageRepForCachingDisplay(in: bar) {
                    v.cacheDisplay(in: bar, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent(name))
                }
            }
            func key(_ ch: String) {
                let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                         context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: 0)!
                c.debugCanvas.keyDown(with: e)
            }
            var log: [String] = []
            key("l")
            log.append("按 L：工具=\(c.debugCanvas.tool.map { "\($0)" } ?? "nil") 线头=\(c.debugCanvas.style.head)")
            snap("bar-line.png")
            key("a")
            log.append("按 A：线头=\(c.debugCanvas.style.head)")
            key("h")
            log.append("按 H：工具=\(c.debugCanvas.tool.map { "\($0)" } ?? "nil") 荧光笔=\(c.debugCanvas.style.highlighter)")
            snap("bar-pen.png")
            c.debugHandle("tool:\(Tool.rect.rawValue)")
            c.debugCanvas.applyStyle { $0.dashed = true }
            c.debugHandle("style")
            snap("bar-rect.png")
            c.debugHandle("tool:\(Tool.text.rawValue)")
            snap("bar-text.png")
            // 选中已有标注后改样式只改它支持的项
            c.debugCanvas.marks = [Mark(tool: .rect, color: .red, width: 4, points: [.zero, CGPoint(x: 50, y: 50)])]
            c.debugCanvas.markIndexSelectForTest(0)
            c.debugCanvas.applyStyle { $0.dashed = true; $0.head = .both }
            let m = c.debugCanvas.marks[0]
            log.append("选中矩形改样式：虚线=\(m.style.dashed) 线头没变=\(m.style.head == .end)")
            try? log.joined(separator: "\n").write(to: outDir.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }

    /// 裁剪自检：编辑器里裁掉左上一块，检查尺寸、标注平移、撤销、导出；截下裁剪中和裁剪后的窗口
    @MainActor
    static func runCrop(image: URL, outDir: URL) {
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let work = outDir.appendingPathComponent("work.png")
        try? FileManager.default.removeItem(at: work)
        try? FileManager.default.copyItem(at: image, to: work)
        EditorWindowController.open(url: work)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.delegate is EditorWindowController }),
                  let c = w.delegate as? EditorWindowController, let v = w.contentView else { NSApp.terminate(nil); return }
            let cv = c.debugCanvas
            var log: [String] = []
            func snap(_ name: String) {
                v.layoutSubtreeIfNeeded(); v.display()
                if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent(name))
                }
            }
            let orig = cv.imageSize, origPx = cv.source.width
            cv.marks = [Mark(tool: .rect, color: .systemRed, width: 4, points: [CGPoint(x: 200, y: 150), CGPoint(x: 300, y: 220)])]
            c.debugHandle("crop")
            cv.debugSetCrop(CGRect(x: 100, y: 50, width: orig.width - 200, height: orig.height - 100))
            snap("1-cropping.png")
            cv.applyCrop()
            let m = cv.marks[0]
            log.append("原图 \(orig) 像素宽 \(origPx)")
            log.append("裁后 \(cv.imageSize) 像素宽 \(cv.source.width) 退出裁剪: \(cv.cropRect == nil)")
            log.append("标注平移到 \(m.points[0])（应为 100,100）")
            snap("2-cropped.png")
            cv.undo()
            log.append("撤销后 \(cv.imageSize) 标注 \(cv.marks[0].points[0])")
            c.debugHandle("crop")
            cv.debugSetCrop(CGRect(x: 0, y: 0, width: orig.width / 2, height: orig.height / 2))
            c.debugHandle("save")   // 裁剪中直接保存：先裁再存
            let saved = NSImage(contentsOf: work)
            log.append("裁剪中保存：文件尺寸 \(saved?.size ?? .zero) 退出裁剪: \(cv.cropRect == nil)")
            try? log.joined(separator: "\n").write(to: outDir.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }

    /// 钉图自检（配合 --history-file / --save-folder）：右键菜单内容、透明度、穿透与恢复、保存、原始大小
    @MainActor
    static func runPin(image: URL, outDir: URL) {
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        var log: [String] = []
        let vf = NSScreen.main!.visibleFrame
        let isz = NSImage(contentsOf: image)?.size ?? NSSize(width: 3, height: 2)
        let want = NSRect(x: vf.minX + 100, y: vf.minY + 120, width: 150, height: 150 * isz.height / isz.width)
        PinWindow.remember(rect: want, for: image)
        PinWindow.pin(url: image)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let w = PinWindow.open.last else { NSApp.terminate(nil); return }
            log.append("原位: 左下 \(w.frame.origin == want.origin) 宽 \(w.frame.width)（应为 150） 初始透明度 \(w.alphaValue)（应为 1）")
            let m = w.contextMenu()
            log.append("菜单: " + m.items.map { $0.isSeparatorItem ? "|" : $0.title }.joined(separator: " "))
            func perform(_ title: String, in menu: NSMenu) {
                guard let i = menu.items.first(where: { $0.title == title }), let a = i.action else { log.append("找不到 \(title)"); return }
                NSApp.sendAction(a, to: i.target, from: i)
            }
            perform("50%", in: m.items.first { $0.title == "透明度" }!.submenu!)
            log.append("选 50% 后透明度: \(w.alphaValue)")
            perform("鼠标穿透", in: m)
            log.append("穿透: \(w.ignoresMouseEvents) 有穿透: \(PinWindow.anyClickThrough)")
            PinWindow.restoreAllClicks()
            log.append("恢复后穿透: \(w.ignoresMouseEvents)")
            w.setControlsVisible(true)
            perform("保存到截图文件夹", in: m)
            log.append("保存后位置在截图文件夹: \(w.url.deletingLastPathComponent().path == Prefs.saveFolder.path) 文件存在: \(FileManager.default.fileExists(atPath: w.url.path)) 原图还在: \(FileManager.default.fileExists(atPath: image.path))")
            log.append("保存后菜单项: \(w.contextMenu().items[1].title)")
            perform("原始大小", in: m)
            log.append("原始大小: \(w.frame.size)")
            PinWindow.pin(url: image)
            if let w2 = PinWindow.open.last, w2 !== w { log.append("第二张初始透明度: \(w2.alphaValue)（应为 1）"); w2.closePin() }
            w.flash("透明度 50%")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                if let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent("pin.png"))
                }
                try? log.joined(separator: "\n").write(to: outDir.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
        }
    }

    /// 缩略图弹出自检：模拟「回车 → 焦点还给原 app → 弹缩略图」，多次弹出，检查窗口是否真的在屏幕上可见
    @MainActor
    static func runThumbFlow(image: URL, out: URL) {
        var log: [String] = []
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        var round = 0
        func step() {
            guard round < 8 else {
                try? log.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
                NSApp.terminate(nil); return
            }
            round += 1
            NSApp.activate(ignoringOtherApps: true)
            finder?.activate()              // 和 close() 一样：先把焦点还回去
            let delay = [0.0, 0.05, 0.0, 0.2, 0.0, 0.0, 0.1, 0.0][round - 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                ThumbnailManager.shared.show(url: image)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    let ps = ThumbnailManager.shared.debugPanels
                    let p = ps.first!
                    let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(p.windowNumber)) as? [[String: Any]])?.first
                    let onscreen = info?[kCGWindowIsOnscreen as String] as? Bool ?? false
                    let alpha = info?[kCGWindowAlpha as String] as? Double ?? -1
                    let b = info?[kCGWindowBounds as String] as? [String: Double] ?? [:]
                    log.append("第\(round)次 delay=\(delay) 面板数=\(ps.count) visible=\(p.isVisible) occlusion可见=\(p.occlusionState.contains(.visible)) onscreen=\(onscreen) alpha=\(alpha) frame=\(p.frame.origin) home=\(p.homeOrigin) cg=\(b["X"] ?? -1),\(b["Y"] ?? -1)")
                    step()
                }
            }
        }
        step()
    }

    /// 启动后第一张截图自检（必须配合 --history-file 指向临时目录）：写文件 → 加历史 → 弹缩略图，文件不能被清理掉；
    /// 再检查清理孤儿文件时：刚建的保留，10 分钟前的删除
    @MainActor
    static func runFirstShot(image: URL, out: URL) {
        var log: [String] = []
        let fm = FileManager.default
        guard CommandLine.arguments.contains("--history-file") else {
            try? "必须传 --history-file 临时路径，不碰真实缓存".write(to: out, atomically: true, encoding: .utf8)
            NSApp.terminate(nil); return
        }
        // 和 OverlayController.finish 一样的顺序
        // 用写入而不是复制：复制会保留源文件的创建时间，和真实截图（新写入）不一样
        guard let data = try? Data(contentsOf: image) else {
            try? "读不到测试图片".write(to: out, atomically: true, encoding: .utf8)
            NSApp.terminate(nil); return
        }
        let url = History.newCaptureURL()
        try? data.write(to: url)
        History.shared.add(url)
        ThumbnailManager.shared.show(url: url)
        log.append("第一张：文件还在 \(fm.fileExists(atPath: url.path))，进了历史 \(History.shared.items.first?.path == url.standardizedFileURL.path)，弹出缩略图 \(ThumbnailManager.shared.debugPanels.count == 1)")
        let fresh = History.cacheDir.appendingPathComponent("刚写的孤儿.png")
        let stale = History.cacheDir.appendingPathComponent("旧孤儿.png")
        try? data.write(to: fresh)
        try? data.write(to: stale)
        try? fm.setAttributes([.creationDate: Date().addingTimeInterval(-600)], ofItemAtPath: stale.path)
        History.shared.cleanOrphans()
        log.append("清理：刚写的保留 \(fm.fileExists(atPath: fresh.path))，旧的删除 \(!fm.fileExists(atPath: stale.path))，历史里的保留 \(fm.fileExists(atPath: url.path))")
        try? log.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    /// 双指横扫自检（配合 --history-file / --save-folder 用临时位置）：左扫保存、小幅右扫弹回、竖扫不动、大幅右扫关闭
    @MainActor
    static func runSwipe(image: URL, out: URL) {
        var log: [String] = []
        let cached = History.newCaptureURL()
        try? FileManager.default.copyItem(at: image, to: cached)
        History.shared.add(cached)
        ThumbnailManager.shared.show(url: cached)
        func swipe(_ v: ThumbnailView, _ dx: CGFloat, _ dy: CGFloat) {
            v.swipe(.began, dx: 0, dy: 0)
            for _ in 0..<10 { v.swipe(.changed, dx: dx / 10, dy: dy / 10) }
            v.swipe(.ended, dx: 0, dy: 0)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard let p = ThumbnailManager.shared.debugPanels.first else { NSApp.terminate(nil); return }
            let home = p.homeOrigin
            log.append("开始 frame=\(p.frame.origin) home=\(home) 在缓存里: \(History.isInCache(p.url))")
            swipe(p.debugView, -100, 0)
            log.append("左扫后在缓存里: \(History.isInCache(p.url)) 文件在: \(p.url.deletingLastPathComponent().lastPathComponent) 存在: \(FileManager.default.fileExists(atPath: p.url.path))")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                log.append("左扫后 frame=\(p.frame.origin) home=\(home) 回原位: \(p.frame.origin == home) 还显示: \(p.isPresented)")
                swipe(p.debugView, 30, 0)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    log.append("右扫 30 后回原位: \(p.frame.origin == home) 还显示: \(p.isPresented)")
                    swipe(p.debugView, 5, -120)
                    log.append("竖扫后原位: \(p.frame.origin == home) 还显示: \(p.isPresented)")
                    swipe(p.debugView, 120, 0)
                    log.append("右扫 120 后还显示: \(p.isPresented)")
                    try? log.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
                }
            }
        }
    }

    /// 快捷键自检：用独立设置；模拟录制各种按键，检查保存、冲突提示、注册结果，最后渲染窗口
    @MainActor
    static func runShortcuts(outDir: URL) {
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        ShortcutAction.allCases.forEach { $0.resetToDefault() }
        ShortcutCenter.shared.reload()
        var log: [String] = ["默认: " + ShortcutAction.allCases.map { "\($0.title)=\($0.shortcut?.display ?? "-")" }.joined(separator: " ")]
        log.append("注册失败: \(ShortcutCenter.shared.failed.map(\.title))")
        ShortcutsWindowController.show()
        guard let w = ShortcutsWindowController.debugCurrent, let r = w.debugRecorder(.capture) else { NSApp.terminate(nil); return }
        func press(_ code: Int, _ m: NSEvent.ModifierFlags, _ name: String) {
            r.startRecording()
            r.handle(keyCode: code, modifiers: m)
            log.append("\(name): 截图=\(ShortcutAction.capture.shortcut?.display ?? "未设置") 录制中=\(r.isRecording) 提示=\(w.debugMessage)")
            r.stopRecording()
        }
        press(kVK_ANSI_S, [], "只按 S")
        press(kVK_ANSI_S, [.shift], "⇧S")
        press(kVK_ANSI_O, [.control, .option], "⌃⌥O（和识别文字重复）")
        press(kVK_ANSI_3, [.command, .shift], "⌘⇧3（系统截图）")
        press(kVK_ANSI_X, [.control, .option, .command], "⌃⌥⌘X")
        log.append("⌃⌥⌘X 注册失败: \(ShortcutCenter.shared.failed.contains(.capture))")
        press(kVK_F5, [], "F5")
        press(kVK_Escape, [], "Esc")
        r.clear()
        log.append("清除后: \(ShortcutAction.capture.shortcut?.display ?? "未设置") 提示=\(w.debugMessage)")
        // 菜单项显示
        let mi = NSMenuItem(title: "t", action: nil, keyEquivalent: "")
        Shortcut(keyCode: kVK_F5, modifiers: []).apply(to: mi)
        log.append("F5 菜单键: \(mi.keyEquivalent.unicodeScalars.first!.value == UInt32(NSF5FunctionKey))")
        r.startRecording()
        r.handle(keyCode: kVK_ANSI_A, modifiers: [.control, .option])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if let v = w.window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent("window.png"))
            }
            try? log.joined(separator: "\n").write(to: outDir.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
            UserDefaults.standard.removePersistentDomain(forName: "io.github.yiyanyikong.shotty.selftest")
            NSApp.terminate(nil)
        }
    }

    /// 翻译自检：识别图片后切到译文页，等结果或系统下载提示，截下 Shotty 所有窗口，记录状态
    @MainActor
    static func runTranslate(image: URL, outDir: URL) {
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        var log: [String] = []
        OCRPanel.showRecognizing(fileURL: image)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard let p = OCRPanel.debugLast else { NSApp.terminate(nil); return }
            log.append("原文: \(p.currentText.prefix(80))")
            p.debugShowTranslation()
            log.append("切换后状态: \(p.debugStatus)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                log.append("8 秒后状态: \(p.debugStatus)")
                log.append("8 秒后文本: \(p.currentText.prefix(200))")
                log.append("有附加 sheet: \(p.attachedSheet != nil)")
                Task { @MainActor in
                    let pid = ProcessInfo.processInfo.processIdentifier
                    if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) {
                        let mine = content.windows.filter { $0.owningApplication?.processID == pid && $0.frame.width > 50 }
                        log.append("Shotty 窗口数: \(mine.count)")
                        for (i, w) in mine.enumerated() {
                            let cfg = SCStreamConfiguration()
                            cfg.width = Int(w.frame.width * 2)
                            cfg.height = Int(w.frame.height * 2)
                            cfg.ignoreShadowsSingleWindow = true
                            if let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg) {
                                try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?
                                    .write(to: outDir.appendingPathComponent("win\(i).png"))
                            }
                        }
                    }
                    try? log.joined(separator: "\n").write(to: outDir.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
                    NSApp.terminate(nil)
                }
            }
        }
    }

    /// 回车自检：模拟按键，检查窗口是否关闭、⇧回车是否换行
    @MainActor
    static func runOCREnter(image: URL, out: URL) {
        func key(_ p: NSWindow, shift: Bool) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [],
                                     timestamp: 0, windowNumber: p.windowNumber, context: nil,
                                     characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            p.sendEvent(e)
        }
        var log: [String] = []
        OCRPanel.showRecognizing(fileURL: image)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard let p1 = OCRPanel.debugLast else { NSApp.terminate(nil); return }
            log.append("1 识别后是 key 窗口: \(p1.isKeyWindow)")
            key(p1, shift: false)
            log.append("1 回车后窗口关闭: \(!p1.isVisible)")
            OCRPanel.showRecognizing(fileURL: image)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let p2 = OCRPanel.debugLast, let tv = p2.debugTextView else { NSApp.terminate(nil); return }
                p2.makeFirstResponder(tv)
                tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
                let before = tv.string.count
                key(p2, shift: true)
                log.append("2 编辑时 ⇧回车 换行: \(tv.string.count == before + 1 && p2.isVisible)")
                key(p2, shift: false)
                log.append("2 编辑时回车后窗口关闭: \(!p2.isVisible)")
                log.append("剪贴板末尾是换行: \(NSPasteboard.general.string(forType: .string)?.hasSuffix("\n") == true)")
                try? log.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
        }
    }

    /// 历史自检：需同时传 --history-file，用独立历史文件；images 目录里的 png 依次加入历史
    @MainActor
    static func runHistory(imagesDir: URL, outDir: URL, delegate: AppDelegate) {
        var log: [String] = []
        let h = History.shared
        h.clear()
        let files = ((try? FileManager.default.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for f in files { h.add(f) }
        log.append("加入 \(files.count) 张，历史 \(h.items.count) 条，最前面是最后加的: \(h.items.first?.url.lastPathComponent == files.last?.lastPathComponent)")
        h.add(files[0])
        log.append("重复添加第一张：条数不变 \(h.items.count == files.count)，并顶到最前 \(h.items.first?.url.lastPathComponent == files[0].lastPathComponent)")
        log.append("尺寸记录：\(h.items.first?.sizeLabel ?? "")，时间：\(h.items.first?.timeLabel ?? "")")
        try? FileManager.default.removeItem(at: files[1])
        h.prune()
        log.append("删掉一个文件后自动清理：\(h.items.count == files.count - 1)")
        History.shared.load()
        log.append("重新读取历史文件后条数一致：\(h.items.count == files.count - 1)")
        let menu = delegate.historyMenuItem().submenu!
        log.append("菜单条目：" + menu.items.map { $0.isSeparatorItem ? "—" : $0.title }.joined(separator: " | "))
        log.append("菜单小图：\(menu.items.first?.image.map { "\(Int($0.size.width))×\(Int($0.size.height))" } ?? "无")")
        try? log.joined(separator: "\n").write(to: outDir.appendingPathComponent("history.txt"), atomically: true, encoding: .utf8)

        HistoryWindowController.show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard let w = HistoryWindowController.debugWindow else { NSApp.terminate(nil); return }
            let wid = CGWindowID(w.windowNumber)
            Task { @MainActor in
                if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                   let sw = content.windows.first(where: { $0.windowID == wid }) {
                    let cfg = SCStreamConfiguration()
                    cfg.width = Int(w.frame.width * 2)
                    cfg.height = Int(w.frame.height * 2)
                    cfg.ignoreShadowsSingleWindow = true
                    if let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: sw), configuration: cfg) {
                        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?
                            .write(to: outDir.appendingPathComponent("history-window.png"))
                    }
                }
                NSApp.terminate(nil)
            }
        }
    }

    /// 用 ScreenCaptureKit 只截一个窗口（含标题栏），写成 PNG
    @MainActor
    static func captureWindow(_ w: NSWindow, to out: URL) async {
        let wid = CGWindowID(w.windowNumber)
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let sw = content.windows.first(where: { $0.windowID == wid }) else { return }
        let cfg = SCStreamConfiguration()
        cfg.width = Int(w.frame.width * 2)
        cfg.height = Int(w.frame.height * 2)
        cfg.ignoreShadowsSingleWindow = true
        if let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: sw), configuration: cfg) {
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: out)
        }
    }

    /// 编辑窗口自检：截整个窗口（含标题栏）
    @MainActor
    static func runEditor(image: URL, out: URL) {
        EditorWindowController.open(url: image)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            Task { @MainActor in
                if let w = NSApp.windows.first(where: { $0.isVisible && $0.delegate is EditorWindowController }) {
                    await captureWindow(w, to: out)
                }
                NSApp.terminate(nil)
            }
        }
    }

    /// 缓存自检：必须同时传 --history-file 和 --save-folder（都指向临时目录）
    @MainActor
    static func runCache(sample: URL, out: URL) {
        var log: [String] = []
        let fm = FileManager.default
        let h = History.shared
        h.clear()
        History.limit = 3
        try? fm.createDirectory(at: History.cacheDir, withIntermediateDirectories: true)
        func shot(_ n: Int) -> URL {
            let u = History.cacheDir.appendingPathComponent("截图 测试 \(n).png")
            try? fm.copyItem(at: sample, to: u)
            h.add(u)
            return u
        }
        func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }
        let c1 = shot(1), c2 = shot(2), c3 = shot(3), c4 = shot(4)
        log.append("1 存 4 张、上限 3：最旧的缓存文件被删 \(!exists(c1))，其余在 \(exists(c2) && exists(c3) && exists(c4))，历史 \(h.items.count) 条")
        let saved = h.persist(c4)
        log.append("2 保存 c4：缓存里没了 \(!exists(c4))，文件夹里有 \(saved.map(exists) ?? false)，历史指向新位置 \(h.items.first?.path == saved?.standardizedFileURL.path)，不再算缓存 \(h.items.first?.isCached == false)")
        let c5 = shot(5), c6 = shot(6)
        log.append("3 再存 2 张：c2、c3 缓存被删 \(!exists(c2) && !exists(c3))，已保存的 c4 还在历史里 \(h.items.contains { $0.path == saved?.standardizedFileURL.path })")
        _ = shot(7)
        log.append("4 再存 1 张、已保存的 c4 被挤出历史：文件仍在文件夹里 \(saved.map(exists) ?? false)")
        h.remove(c5)
        log.append("5 从历史移除 c5：缓存文件删掉 \(!exists(c5))")
        let stray = History.cacheDir.appendingPathComponent("孤立.png")
        try? fm.copyItem(at: sample, to: stray)
        h.cleanOrphans()
        log.append("6 缓存里没有记录的文件被清掉 \(!exists(stray))")
        h.clear()
        let left = (try? fm.contentsOfDirectory(atPath: History.cacheDir.path)) ?? []
        log.append("7 清空历史：缓存清空 \(left.isEmpty)，已保存的不动 \(saved.map(exists) ?? false)，c6 删掉 \(!exists(c6))")
        History.limit = 100
        try? log.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    /// 标注选中 / 编辑自检：在编辑窗口里模拟鼠标、键盘操作
    @MainActor
    static func runMarks(image: URL, outDir: URL) {
        EditorWindowController.open(url: image)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.delegate is EditorWindowController }),
                  let c = findCanvas(w.contentView!) else { NSApp.terminate(nil); return }
            var log: [String] = []
            func win(_ p: CGPoint) -> NSPoint {   // 图片坐标 → 窗口坐标
                let r = c.imageRect
                return c.convert(NSPoint(x: r.minX + p.x * c.scale, y: r.minY + p.y * c.scale), to: nil)
            }
            func mouse(_ t: NSEvent.EventType, _ p: CGPoint, clicks: Int = 1) {
                w.sendEvent(NSEvent.mouseEvent(with: t, location: win(p), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!)
            }
            func drag(_ a: CGPoint, _ b: CGPoint) {
                mouse(.leftMouseDown, a)
                for i in 1...5 { let t = CGFloat(i) / 5; mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
                mouse(.leftMouseUp, b)
            }
            func click(_ p: CGPoint, _ n: Int = 1) { mouse(.leftMouseDown, p, clicks: n); mouse(.leftMouseUp, p, clicks: n) }
            func key(_ code: UInt16, _ ch: String, _ mods: NSEvent.ModifierFlags = []) {
                w.makeFirstResponder(c)
                c.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: w.windowNumber,
                                                 context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code)!)
            }
            func pt(_ p: CGPoint) -> String { "(\(Int(p.x.rounded())),\(Int(p.y.rounded())))" }

            c.tool = .arrow
            drag(CGPoint(x: 40, y: 220), CGPoint(x: 140, y: 140))
            log.append("1 画箭头：\(c.marks.count == 1) \(pt(c.marks[0].start))→\(pt(c.marks[0].end))")
            click(CGPoint(x: 90, y: 180))
            log.append("2 点箭头中间选中：\(c.selectedIndex == 0)")
            drag(CGPoint(x: 90, y: 180), CGPoint(x: 120, y: 200))
            log.append("3 拖动移动 +30,+20：\(pt(c.marks[0].start))→\(pt(c.marks[0].end))（应为 (70,240)→(170,160)），数量仍 1：\(c.marks.count == 1)")
            drag(CGPoint(x: 170, y: 160), CGPoint(x: 220, y: 100))
            log.append("4 拖箭头尾端：终点 \(pt(c.marks[0].end))（应为 (220,100)），起点不变 \(pt(c.marks[0].start))")
            c.applyColor(.systemBlue)
            log.append("5 选中后改颜色：变蓝 \(c.marks[0].color == .systemBlue)")
            c.applyWidth(7)
            log.append("6 选中后改粗细：\(c.marks[0].width == 7)")
            c.tool = .rect
            drag(CGPoint(x: 250, y: 30), CGPoint(x: 350, y: 90))
            log.append("7 画矩形：数量 \(c.marks.count)，新画的未选中 \(c.selectedIndex == nil)")
            click(CGPoint(x: 300, y: 30))
            log.append("8 点矩形边框选中（矩形工具下也是选中而不是新画）：\(c.selectedIndex == 1 && c.marks.count == 2)")
            drag(CGPoint(x: 350, y: 90), CGPoint(x: 380, y: 120))
            log.append("9 拖右下角放大：box \(Int(c.marks[1].box.width))×\(Int(c.marks[1].box.height))（应为 130×90），左上角不动 \(pt(c.marks[1].box.origin))")
            key(51, "\u{7f}")
            log.append("10 Delete 删除选中：数量 \(c.marks.count == 1)")
            key(6, "z", .command)
            log.append("11 ⌘Z 撤销删除：数量 \(c.marks.count == 2)")
            key(6, "z", .command)
            log.append("12 再 ⌘Z 撤销放大：box \(Int(c.marks[1].box.width))×\(Int(c.marks[1].box.height))（应为 100×60）")
            click(CGPoint(x: 300, y: 30))
            key(124, "", [.shift])
            log.append("13 ⇧→ 微移 10：x \(Int(c.marks[1].box.minX))（应为 260）")
            key(53, "\u{1b}")
            log.append("14 Esc 先取消选中，窗口还在：\(c.selectedIndex == nil && w.isVisible)")
            c.tool = .text
            click(CGPoint(x: 30, y: 30))
            if let tf = c.subviews.compactMap({ $0 as? NSTextField }).first {
                tf.stringValue = "原来的字"
                w.makeFirstResponder(c)
            }
            log.append("15 写文字：\(c.marks.last?.text == "原来的字")")
            let ti = c.marks.count - 1
            mouse(.leftMouseDown, CGPoint(x: 40, y: 40), clicks: 1); mouse(.leftMouseUp, CGPoint(x: 40, y: 40), clicks: 1)
            mouse(.leftMouseDown, CGPoint(x: 40, y: 40), clicks: 2); mouse(.leftMouseUp, CGPoint(x: 40, y: 40), clicks: 2)
            let tf2 = c.subviews.compactMap { $0 as? NSTextField }.first
            log.append("16 双击文字进入编辑，带原文：\(tf2?.stringValue == "原来的字")")
            tf2?.stringValue = "改过的字"
            w.makeFirstResponder(c)
            log.append("17 改完文字：\(c.marks[ti].text == "改过的字")，数量不变 \(c.marks.count == ti + 1)")
            click(CGPoint(x: 300, y: 30))
            Task { @MainActor in
                await captureWindow(w, to: outDir.appendingPathComponent("marks.png"))
                try? log.joined(separator: "\n").write(to: outDir.appendingPathComponent("marks.txt"), atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
        }
    }

    /// 单独截窗口自检：真实截 Shotty 自己的编辑窗口，再在假屏幕的选区里走一遍单击窗口、贴图、导出
    @MainActor
    static func runWindowShot(image: URL, outDir: URL) {
        EditorWindowController.open(url: image)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            Task { @MainActor in
                var log: [String] = []
                guard let ew = NSApp.windows.first(where: { $0.isVisible && $0.delegate is EditorWindowController }),
                      let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                      let sw = content.windows.first(where: { $0.windowID == CGWindowID(ew.windowNumber) }) else { NSApp.terminate(nil); return }
                let screen = NSScreen.main!
                let scale = screen.backingScaleFactor
                let local = CGRect(x: ew.frame.minX - screen.frame.minX, y: screen.frame.maxY - ew.frame.maxY,
                                   width: ew.frame.width, height: ew.frame.height)
                guard let shot = await WindowShot.capture(sw, windowRect: local, scale: scale, withShadow: true),
                      let sh = shot.shadowed else { log.append("截窗口失败"); finish(log, outDir); return }
                log.append("1 干净版 \(shot.clean.width)×\(shot.clean.height)，应为 \(Int(ew.frame.width * scale))×\(Int(ew.frame.height * scale))")
                let inner = AlphaScan(sh).bounds(minAlpha: 250)
                log.append("2 带阴影版 \(sh.width)×\(sh.height)，里面窗口 \(Int(inner?.width ?? 0))×\(Int(inner?.height ?? 0))（应接近干净版），窗口左上偏移 \(Int(shot.shadowWindowOrigin.x)),\(Int(shot.shadowWindowOrigin.y))")
                let corner = AlphaScan(sh).bounds(minAlpha: 1)
                log.append("3 四周有阴影边：左右边距 \(Int(shot.shadowWindowOrigin.x))、\(sh.width - Int(shot.shadowWindowOrigin.x) - Int(inner?.width ?? 0))，整张都有内容 \(corner?.width == CGFloat(sh.width))")
                try? NSBitmapImageRep(cgImage: sh).representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent("shadow.png"))
                ew.close()

                // 选区：假屏幕 + 一个假窗口，位置大小和编辑窗口一样，上面再盖一块「挡住的窗口」
                let size = screen.frame.size
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                           bytesPerRow: 0, bitsPerPixel: 0)!
                rep.size = size
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                NSColor.systemGray.setFill(); NSRect(origin: .zero, size: size).fill()
                NSColor.systemOrange.setFill()   // 挡在窗口中间的东西
                NSRect(x: local.midX - 60, y: size.height - local.midY - 60, width: 120, height: 120).fill()
                NSGraphicsContext.restoreGraphicsState()
                let primaryTop = (NSScreen.screens.first?.frame.height ?? size.height) - screen.frame.maxY
                let globalRect = local.offsetBy(dx: screen.frame.minX, dy: primaryTop)
                let c = OverlayController.present(shots: [(screen, rep.cgImage!)], windowRects: [globalRect], previousApp: nil)
                let view = c.overlayWindows[0].overlay
                let ow = c.overlayWindows[0]
                try? await Task.sleep(nanoseconds: 300_000_000)
                func ev(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
                    NSEvent.mouseEvent(with: t, location: view.convert(p, to: nil), modifierFlags: [], timestamp: 0,
                                       windowNumber: ow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                let center = CGPoint(x: local.midX, y: local.midY)
                ow.sendEvent(ev(.leftMouseDown, center)); ow.sendEvent(ev(.leftMouseUp, center))
                log.append("4 单击窗口：选区等于窗口 \(view.selection == local)")
                let before = PixelReader(view.source).rgb(x: Int(center.x * scale), y: Int(center.y * scale))
                view.applyWindowShot(shot)
                let after = PixelReader(view.source).rgb(x: Int(center.x * scale), y: Int(center.y * scale))
                log.append("5 贴入干净窗口画面：中心原来是橙色挡板 \(before)，贴完不是橙色 \(after != before)")
                view.marks = [Mark(tool: .rect, color: .systemRed, width: 4, points: [CGPoint(x: local.minX + 20, y: local.minY + 20), CGPoint(x: local.minX + 200, y: local.minY + 100)])]
                if let d = view.exportPNG(), let out = NSBitmapImageRep(data: d) {
                    log.append("6 带阴影导出：\(out.pixelsWide)×\(out.pixelsHigh)（应等于带阴影版 \(sh.width)×\(sh.height)），左上角透明 \(out.colorAt(x: 0, y: 0)?.alphaComponent ?? 1 < 0.05)")
                    try? d.write(to: outDir.appendingPathComponent("export-shadow.png"))
                }
                view.debugSelect(local.insetBy(dx: 10, dy: 10), tool: nil)
                if let d = view.exportPNG(), let out = NSBitmapImageRep(data: d) {
                    log.append("7 调整选区后退回普通导出：\(out.pixelsWide)×\(out.pixelsHigh)（应为 \(Int((local.width - 20) * scale))×\(Int((local.height - 20) * scale))）")
                }
                c.cancel()
                finish(log, outDir)
            }
        }
        func finish(_ log: [String], _ dir: URL) {
            try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("windowshot.txt"), atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }

    /// 拼接单元测试：合成长内容 + 固定顶栏底栏，按一串滚动量截帧喂给 Stitcher，和正确结果逐像素比
    @MainActor
    static func runStitch(outDir: URL) {
        var log: [String] = []
        let W = 800, contentH = 6000, viewH = 1000, headH = 120, footH = 80
        func ctx(_ w: Int, _ h: Int) -> CGContext {
            CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        // 长内容：每 60 像素一行文字 + 色块，行行不同
        let cc = ctx(W, contentH)
        cc.setFillColor(NSColor.white.cgColor); cc.fill(CGRect(x: 0, y: 0, width: W, height: contentH))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cc, flipped: false)
        for i in 0..<(contentH / 60) {
            let yTop = i * 60
            let y = CGFloat(contentH - yTop - 60)
            NSColor(hue: CGFloat(i % 17) / 17, saturation: 0.5, brightness: 0.9, alpha: 1).setFill()
            NSRect(x: 20, y: y + 10, width: CGFloat(40 + (i * 37) % 300), height: 40).fill()
            NSAttributedString(string: "第 \(i) 行  Line \(i)  " + String(repeating: "abc", count: i % 9), attributes: [.font: NSFont.systemFont(ofSize: 24)])
                .draw(at: NSPoint(x: 380, y: y + 14))
        }
        NSGraphicsContext.restoreGraphicsState()
        let content = cc.makeImage()!
        // 悬浮按钮：在屏幕上固定位置（正文区第 820~900 行、x 560~640），白底灰边，对比度很低
        func drawFloating(_ c: CGContext, frameH: Int, topOffset: Int, alpha: CGFloat) {
            let r = CGRect(x: 560, y: frameH - (topOffset + 900), width: 80, height: 80)
            c.saveGState()
            c.setAlpha(alpha)
            c.setFillColor(NSColor(white: 0.97, alpha: 1).cgColor); c.fillEllipse(in: r)
            c.setStrokeColor(NSColor(white: 0.75, alpha: 1).cgColor); c.setLineWidth(3); c.strokeEllipse(in: r.insetBy(dx: 2, dy: 2))
            c.setFillColor(NSColor(white: 0.3, alpha: 1).cgColor); c.fill(CGRect(x: r.midX - 4, y: r.minY + 20, width: 8, height: 40))
            c.restoreGState()
        }
        func frame(_ o: Int, header: Bool = true, floating: CGFloat? = nil) -> CGImage {
            let H = viewH + (header ? headH + footH : 0)
            let c = ctx(W, H)
            let top = header ? headH : 0
            if header {
                c.setFillColor(NSColor.systemIndigo.cgColor); c.fill(CGRect(x: 0, y: H - headH, width: W, height: headH))
                c.setFillColor(NSColor.systemGreen.cgColor); c.fill(CGRect(x: 0, y: 0, width: W, height: footH))
                c.setFillColor(NSColor.white.cgColor); c.fill(CGRect(x: 30, y: H - headH + 40, width: 200, height: 30))
            }
            let slice = content.cropping(to: CGRect(x: 0, y: o, width: W, height: viewH))!
            c.draw(slice, in: CGRect(x: 0, y: H - top - viewH, width: W, height: viewH))
            if let a = floating { drawFloating(c, frameH: H, topOffset: top, alpha: a) }
            return c.makeImage()!
        }
        func expected(_ maxO: Int, header: Bool = true) -> CGImage {
            let H = maxO + viewH + (header ? headH + footH : 0)
            let c = ctx(W, H)
            let f0 = frame(0, header: header)
            let top = header ? headH : 0
            if header {
                c.draw(f0.cropping(to: CGRect(x: 0, y: 0, width: W, height: headH))!, in: CGRect(x: 0, y: H - headH, width: W, height: headH))
                c.draw(f0.cropping(to: CGRect(x: 0, y: f0.height - footH, width: W, height: footH))!, in: CGRect(x: 0, y: 0, width: W, height: footH))
            }
            let slice = content.cropping(to: CGRect(x: 0, y: 0, width: W, height: maxO + viewH))!
            c.draw(slice, in: CGRect(x: 0, y: H - top - (maxO + viewH), width: W, height: maxO + viewH))
            return c.makeImage()!
        }
        func meanDiff(_ a: CGImage, _ b: CGImage) -> Double {
            guard a.width == b.width, a.height == b.height else { return -1 }
            let sa = Stitcher.signature(a), sb = Stitcher.signature(b)
            return Double(zip(sa, sb).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(sa.count)
        }
        func run(_ name: String, _ offsets: [Int], header: Bool = true) -> (Stitcher, CGImage?) {
            let st = Stitcher()
            let t0 = Date()
            for o in offsets { st.add(frame(o, header: header)) }
            let ms = Int(Date().timeIntervalSince(t0) * 1000 / Double(offsets.count))
            let img = st.compose()
            if let img { try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent("\(name).png")) }
            log.append("  每帧耗时约 \(ms) ms")
            return (st, img)
        }
        // 1 正常往下滚（含停住、往回滚），有固定顶栏底栏
        let o1 = [0, 150, 400, 400, 300, 700, 1100, 1500, 1900, 2300, 2700, 3100, 3500, 3900, 4300, 4700, 5000]
        let (s1, r1) = run("stitch-1", o1)
        let e1 = expected(5000)
        log.insert("1 正常滚动+停住+回滚：高度 \(r1?.height ?? 0)（应为 \(e1.height)），断开 \(s1.gaps) 次，和正确结果平均差 \(String(format: "%.2f", r1.map { meanDiff($0, e1) } ?? -1))（0 为完全一致）", at: log.count - 1)
        // 2 没有固定栏
        let (s2, r2) = run("stitch-2", [0, 333, 777, 1200, 1650, 2000], header: false)
        let e2 = expected(2000, header: false)
        log.insert("2 无固定栏：高度 \(r2?.height ?? 0)（应为 \(e2.height)），断开 \(s2.gaps) 次，平均差 \(String(format: "%.2f", r2.map { meanDiff($0, e2) } ?? -1))", at: log.count - 1)
        // 3 滚太快
        let (s3, r3) = run("stitch-3", [0, 300, 1500, 1800])
        log.insert("3 滚太快（300→1500 跳 1200 行）：记为断开 \(s3.gaps) 次（应 ≥1），仍有结果 \(r3 != nil)", at: log.count - 1)
        // 4 悬浮按钮（不跟着滚，透明度逐帧变化模拟淡入淡出）：正确结果里按钮只出现一次，在最后一帧的位置
        do {
            let alphas: [CGFloat] = [1, 0.5, 0.8, 1, 0.6, 1, 0.9, 0.5, 1, 0.7, 1, 1, 0.8, 1, 0.6, 1, 1]
            let st = Stitcher()
            for (i, o) in o1.enumerated() { st.add(frame(o, floating: alphas[i % alphas.count])) }
            let img = st.compose()
            let e = expected(5000)
            let ec = ctx(e.width, e.height)
            ec.draw(e, in: CGRect(x: 0, y: 0, width: e.width, height: e.height))
            let lastH = viewH + headH + footH
            // 最后一帧占结果最下面 lastH 行；按钮在那一帧里的位置
            drawFloating(ec, frameH: lastH, topOffset: headH, alpha: alphas[(o1.count - 1) % alphas.count])
            let e4 = ec.makeImage()!
            if let img { try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent("stitch-4.png")) }
            log.append("4 悬浮按钮+淡入淡出：高度 \(img?.height ?? 0)（应为 \(e4.height)），断开 \(st.gaps) 次，和正确结果平均差 \(String(format: "%.2f", img.map { meanDiff($0, e4) } ?? -1))")
        }
        try? log.joined(separator: "\n").write(to: outDir.appendingPathComponent("stitch.txt"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    /// 长截图端到端：真实窗口里放一张长图，程序一步步往下滚，ScrollCaptureSession 实际截屏拼接，最后和原图比
    /// 必须同时传 --history-file（临时文件）
    @MainActor
    static func runScroll(outDir: URL) {
        let docW: CGFloat = 600, docH: CGFloat = 2400, viewH: CGFloat = 420
        let scale = NSScreen.main!.backingScaleFactor
        // 长图：每 50 点一行文字 + 色块
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(docW * scale), pixelsHigh: Int(docH * scale), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: docW, height: docH)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: docW, height: docH).fill()
        for i in 0..<Int(docH / 50) {
            let y = docH - CGFloat(i + 1) * 50
            NSColor(hue: CGFloat(i % 13) / 13, saturation: 0.45, brightness: 0.92, alpha: 1).setFill()
            NSRect(x: 16, y: y + 8, width: CGFloat(30 + (i * 53) % 220), height: 34).fill()
            NSAttributedString(string: "第 \(i) 行 · Row \(i)", attributes: [.font: NSFont.systemFont(ofSize: 18)]).draw(at: NSPoint(x: 300, y: y + 14))
        }
        NSGraphicsContext.restoreGraphicsState()
        let docImage = NSImage(size: rep.size); docImage.addRepresentation(rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent("scroll-doc.png"))

        final class Doc: NSView {
            var image: NSImage?
            override var isFlipped: Bool { true }
            override func draw(_ r: NSRect) { image?.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil) }
        }
        let doc = Doc(frame: NSRect(x: 0, y: 0, width: docW, height: docH))
        doc.image = docImage
        let win = NSWindow(contentRect: NSRect(x: 200, y: 200, width: docW, height: viewH), styleMask: [.titled], backing: .buffered, defer: false)
        win.title = "长截图测试"
        let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: docW, height: viewH))
        sv.documentView = doc
        sv.hasVerticalScroller = false
        sv.drawsBackground = false
        win.contentView = sv
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        sv.contentView.scroll(to: .zero)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            Task { @MainActor in
                var log: [String] = []
                guard let screen = win.screen else { NSApp.terminate(nil); return }
                let g = win.convertToScreen(sv.convert(sv.bounds, to: nil))
                let local = CGRect(x: g.minX - screen.frame.minX, y: screen.frame.maxY - g.maxY, width: g.width, height: g.height)
                await ScrollCaptureSession.start(screen: screen, rect: local, includeOwnWindows: true)
                guard let session = ScrollCaptureSession.current else { NSApp.terminate(nil); return }
                try? await Task.sleep(nanoseconds: 400_000_000)
                let pw = session.debugWindows[1]
                log.append("6 刚开始：预览 \(Int(pw.frame.width))×\(Int(pw.frame.height))（选区 \(Int(g.width))×\(Int(g.height))，1:1 时应相同），底部和选区底部对齐 \(abs(pw.frame.minY - g.minY) < 1)")
                await captureWindow(pw, to: outDir.appendingPathComponent("preview-start.png"))
                // 接近触控板的快速平滑滚动：每 16 毫秒滚 15 点（约 940 点 / 秒）
                var y: CGFloat = 0
                let t0 = Date()
                while y < docH - viewH {
                    y = min(y + 15, docH - viewH)
                    sv.contentView.scroll(to: NSPoint(x: 0, y: y))
                    sv.reflectScrolledClipView(sv.contentView)
                    try? await Task.sleep(nanoseconds: 16_000_000)
                }
                log.append("8 滚完整篇用了 \(String(format: "%.1f", Date().timeIntervalSince(t0))) 秒")
                try? await Task.sleep(nanoseconds: 500_000_000)
                let gaps = session.debugStitcher.gaps
                let shifts = session.debugStitcher.debugLog.compactMap { $0.split(separator: " ").dropFirst(5).first }
                log.append("0 收到 \(session.debugFrames) 帧有变化的画面，每帧算出的滚动量（像素）：" + shifts.prefix(40).joined(separator: " "))
                log.append("4 回车 / Esc 临时全局键注册成功：\(session.keysRegistered)")
                let pv = session.debugWindows[1]
                log.append("7 滚完：预览高 \(Int(pv.frame.height))（往上长到屏幕顶部为止），底部仍和选区底部对齐 \(abs(pv.frame.minY - g.minY) < 1)")
                // 预览最下面一屏 = 框里现在的画面（原图最后一屏）
                let pvURL = outDir.appendingPathComponent("preview-end.png")
                await captureWindow(pv, to: pvURL)
                if let pimg = NSImage(contentsOf: pvURL)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    let rows = Int(viewH * scale)
                    let a = pimg.cropping(to: CGRect(x: 0, y: pimg.height - rows, width: pimg.width, height: rows))!
                    let b = rep.cgImage!.cropping(to: CGRect(x: 0, y: Int((docH - viewH) * scale), width: Int(docW * scale), height: rows))!
                    let sa = Stitcher.signature(a), sb = Stitcher.signature(b)
                    let d = Double(zip(sa, sb).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(max(sa.count, 1))
                    log.append("9 预览最下面一屏和框里画面逐行对比：平均差 \(String(format: "%.2f", d))（接近 0 即一一对应），预览图 \(pimg.width)×\(pimg.height)")
                }
                for (i, w) in session.debugWindows.enumerated() {
                    await captureWindow(w, to: outDir.appendingPathComponent("scroll-ui-\(i).png"))
                    log.append("界面窗口 \(i)：\(type(of: w)) \(Int(w.frame.minX)),\(Int(w.frame.minY)) \(Int(w.frame.width))×\(Int(w.frame.height))")
                }
                log.append("测试窗口（选区）：\(Int(g.minX)),\(Int(g.minY)) \(Int(g.width))×\(Int(g.height))")
                session.finish(.copy)
                log.append("5 完成后回车 / Esc 已释放：\(ScrollCaptureSession.current == nil)")
                win.orderOut(nil)
                guard let item = History.shared.items.first, let out = NSImage(contentsOf: item.url),
                      let outCG = out.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    log.append("没有得到结果"); finish(log); return
                }
                log.append("1 结果 \(outCG.width)×\(outCG.height) 像素（应为 \(Int(docW * scale))×\(Int(docH * scale))，即整篇长图）")
                log.append("2 断开 \(gaps) 次（应为 0）")
                let a = Stitcher.signature(outCG), b = Stitcher.signature(rep.cgImage!)
                if a.count == b.count {
                    let d = Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
                    log.append("3 和原图平均差 \(String(format: "%.2f", d))（接近 0 为一致）")
                } else {
                    log.append("3 高度不同，无法逐行比")
                }
                try? FileManager.default.copyItem(at: item.url, to: outDir.appendingPathComponent("scroll-result.png"))
                finish(log)
            }
        }
        func finish(_ log: [String]) {
            try? log.joined(separator: "\n").write(to: outDir.appendingPathComponent("scroll.txt"), atomically: true, encoding: .utf8)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
        }
    }

    private static func findCanvas(_ v: NSView) -> CanvasView? {
        if let c = v as? CanvasView { return c }
        for s in v.subviews { if let c = findCanvas(s) { return c } }
        return nil
    }
}
