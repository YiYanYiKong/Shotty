import AppKit
import ScreenCaptureKit

/// 单独截一个窗口（不受其他窗口遮挡），可选带系统阴影
struct WindowShot {
    let windowRect: CGRect          // 窗口在这块屏幕上的位置（屏幕内翻转坐标，点）
    let clean: CGImage              // 只有窗口本身，原始分辨率
    var shadowed: CGImage?          // 带阴影的透明背景版（只在开了阴影选项时截）
    var shadowWindowOrigin: CGPoint = .zero   // 带阴影图里窗口左上角的位置（像素）

    /// scale：屏幕像素 / 点
    static func capture(_ w: SCWindow, windowRect: CGRect, scale: CGFloat, withShadow: Bool) async -> WindowShot? {
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let pw = Int(w.frame.width * scale), ph = Int(w.frame.height * scale)
        guard let clean = await grab(filter, width: pw, height: ph, shadow: false) else { return nil }
        var shot = WindowShot(windowRect: windowRect, clean: clean)
        if withShadow, let s = await captureShadowed(filter, windowPixelWidth: pw, width: pw, height: ph) {
            shot.shadowed = s.image
            shot.shadowWindowOrigin = s.windowOrigin
        }
        return shot
    }

    private static func grab(_ f: SCContentFilter, width: Int, height: Int, shadow: Bool) async -> CGImage? {
        let cfg = SCStreamConfiguration()
        cfg.width = width
        cfg.height = height
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = !shadow
        cfg.captureResolution = .best
        return try? await SCScreenshotManager.captureImage(contentFilter: f, configuration: cfg)
    }

    /// 带阴影截图：系统会把「窗口 + 阴影」缩小塞进给定尺寸。先截一次量出缩小比例，再放大画布重截，最后裁掉多余透明边
    private static func captureShadowed(_ f: SCContentFilter, windowPixelWidth: Int, width: Int, height: Int)
        async -> (image: CGImage, windowOrigin: CGPoint)? {
        guard let probe = await grab(f, width: width, height: height, shadow: true),
              let win = AlphaScan(probe).bounds(minAlpha: 250), win.width > 0 else { return nil }
        let k = CGFloat(windowPixelWidth) / win.width
        guard let big = await grab(f, width: Int((CGFloat(width) * k).rounded()), height: Int((CGFloat(height) * k).rounded()), shadow: true),
              let all = AlphaScan(big).bounds(minAlpha: 1),
              let trimmed = big.cropping(to: all),
              let w2 = AlphaScan(trimmed).bounds(minAlpha: 250) else { return nil }
        return (trimmed, w2.origin)
    }
}

/// 找图里透明度达到某值的像素范围（像素坐标，左上为原点）
struct AlphaScan {
    private let width: Int, height: Int
    private let data: [UInt8]

    init(_ img: CGImage) {
        let w = img.width, h = img.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { p in
            if let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        width = w
        height = h
        data = buf
    }

    func bounds(minAlpha: UInt8) -> CGRect? {
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * width * 4
            for x in 0..<width where data[row + x * 4 + 3] >= minAlpha {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}
