// 生成 Shotty 的 app 图标：swiftc make_icon.swift -o /tmp/mkicon && /tmp/mkicon 输出目录
// 输出 AppIcon.iconset（各尺寸 PNG）和 preview.png；再用 iconutil 打包成 AppIcon.icns
import AppKit

func drawIcon(_ size: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        let s = size / 1024
        // macOS 图标标准：1024 画布里 824 的圆角方块，四周留阴影
        let body = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
        let squircle = NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        shadow.shadowBlurRadius = 20 * s
        shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
        shadow.set()
        NSColor.black.setFill()
        squircle.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        squircle.addClip()
        NSGradient(colors: [NSColor(srgbRed: 0.36, green: 0.55, blue: 1.0, alpha: 1),
                            NSColor(srgbRed: 0.42, green: 0.30, blue: 0.92, alpha: 1)])!
            .draw(in: body, angle: -60)
        // 顶部一点高光
        NSGradient(colors: [NSColor(white: 1, alpha: 0.18), NSColor(white: 1, alpha: 0)])!
            .draw(in: NSRect(x: body.minX, y: body.midY, width: body.width, height: body.height / 2), angle: -90)
        NSGraphicsContext.restoreGraphicsState()

        // 取景框四角
        let frame = NSRect(x: 230 * s, y: 300 * s, width: 500 * s, height: 470 * s)
        let arm = 120 * s, lw = 46 * s
        NSColor.white.setStroke()
        for (corner, dx, dy) in [(NSPoint(x: frame.minX, y: frame.maxY), 1.0, -1.0), (NSPoint(x: frame.maxX, y: frame.maxY), -1.0, -1.0),
                                 (NSPoint(x: frame.minX, y: frame.minY), 1.0, 1.0)] {
            let p = NSBezierPath()
            p.move(to: NSPoint(x: corner.x + dx * arm, y: corner.y))
            p.line(to: corner)
            p.line(to: NSPoint(x: corner.x, y: corner.y + dy * arm))
            p.lineWidth = lw
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            p.stroke()
        }

        // 右下角：带白边的小缩略图卡片（Shotty 的招牌）
        let card = NSRect(x: 520 * s, y: 190 * s, width: 330 * s, height: 250 * s)
        NSGraphicsContext.saveGraphicsState()
        let cs = NSShadow()
        cs.shadowColor = NSColor.black.withAlphaComponent(0.35)
        cs.shadowBlurRadius = 28 * s
        cs.shadowOffset = NSSize(width: 0, height: -12 * s)
        cs.set()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: card, xRadius: 26 * s, yRadius: 26 * s).fill()
        NSGraphicsContext.restoreGraphicsState()
        // 卡片里的「截图」：暖色渐变 + 一座小山和太阳
        let pic = card.insetBy(dx: 22 * s, dy: 22 * s)
        let picPath = NSBezierPath(rect: pic)
        NSGraphicsContext.saveGraphicsState()
        picPath.addClip()
        NSGradient(colors: [NSColor(srgbRed: 1.0, green: 0.78, blue: 0.45, alpha: 1),
                            NSColor(srgbRed: 1.0, green: 0.50, blue: 0.45, alpha: 1)])!.draw(in: pic, angle: -90)
        NSColor(white: 1, alpha: 0.9).setFill()
        NSBezierPath(ovalIn: NSRect(x: pic.maxX - 90 * s, y: pic.maxY - 85 * s, width: 50 * s, height: 50 * s)).fill()
        let hill = NSBezierPath()
        hill.move(to: NSPoint(x: pic.minX, y: pic.minY))
        hill.line(to: NSPoint(x: pic.minX + 95 * s, y: pic.minY + 105 * s))
        hill.line(to: NSPoint(x: pic.minX + 160 * s, y: pic.minY + 50 * s))
        hill.line(to: NSPoint(x: pic.minX + 210 * s, y: pic.minY + 95 * s))
        hill.line(to: NSPoint(x: pic.maxX, y: pic.minY + 10 * s))
        hill.line(to: NSPoint(x: pic.maxX, y: pic.minY))
        hill.close()
        NSColor(srgbRed: 0.85, green: 0.33, blue: 0.40, alpha: 1).setFill()
        hill.fill()
        NSGraphicsContext.restoreGraphicsState()
        return true
    }
}

func png(_ img: NSImage, px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    drawIcon(CGFloat(px)).draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let set = out.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! png(drawIcon(CGFloat(base)), px: base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try! png(drawIcon(CGFloat(base * 2)), px: base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try! png(drawIcon(1024), px: 1024).write(to: out.appendingPathComponent("preview.png"))
