import AppKit

// MARK: - 标注模型

enum Tool: Int, CaseIterable {
    case rect, ellipse, arrow, pen, text, mosaic, counter

    var symbol: String {
        switch self {
        case .rect: "rectangle"
        case .ellipse: "circle"
        case .arrow: "arrow.up.right"
        case .pen: "scribble"
        case .text: "textformat"
        case .mosaic: "checkerboard.rectangle"
        case .counter: "1.circle"
        }
    }

    var name: String {
        switch self {
        case .rect: "矩形 (R)"
        case .ellipse: "椭圆 (O)"
        case .arrow: "线条 (A 箭头 / L 直线)"
        case .pen: "画笔 (P / H 荧光笔)"
        case .text: "文字 (T)"
        case .mosaic: "马赛克 (M)"
        case .counter: "序号 (N)"
        }
    }

    var key: String {
        switch self {
        case .rect: "r"; case .ellipse: "o"; case .arrow: "a"; case .pen: "p"
        case .text: "t"; case .mosaic: "m"; case .counter: "n"
        }
    }

    /// 能切实线 / 虚线的工具
    var supportsDash: Bool { self == .rect || self == .ellipse || self == .arrow }
}

/// 线条两端：无（直线）、终点箭头、两端箭头
enum ArrowHead: Int, CaseIterable {
    case none, end, both
    var symbol: String {
        switch self {
        case .none: "line.diagonal"
        case .end: "arrow.up.right"
        case .both: "arrow.up.left.and.arrow.down.right"
        }
    }
    var name: String {
        switch self {
        case .none: "直线 (L)"
        case .end: "箭头 (A)"
        case .both: "双箭头"
        }
    }
}

/// 标注的样式选项（工具栏第二行 / 编辑器工具栏里切换）
struct MarkStyle: Equatable {
    var dashed = false
    var head: ArrowHead = .end
    var highlighter = false
}

struct Mark {
    var tool: Tool
    var color: NSColor
    var width: CGFloat
    var points: [CGPoint]          // 图片坐标（左上角为原点，单位：点）
    var text = ""
    var number = 0
    var style = MarkStyle()

    /// 实际笔画粗细：荧光笔更粗
    var lineWidth: CGFloat { tool == .pen && style.highlighter ? width * 3 + 8 : width }

    var start: CGPoint { points.first ?? .zero }
    var end: CGPoint { points.last ?? .zero }
    var box: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }
    var fontSize: CGFloat { 10 + width * 3 }
}

// MARK: - 绘制（画布和导出共用同一套代码，所见即所得）

enum Renderer {
    /// 在当前 NSGraphicsContext 中画一个标注；上下文须是翻转坐标（左上为原点），单位为图片点
    static func draw(_ m: Mark, source: CGImage, imageSize: CGSize) {
        m.color.setStroke()
        m.color.setFill()
        switch m.tool {
        case .rect:
            let p = NSBezierPath(rect: m.box)
            p.lineWidth = m.width
            p.lineJoinStyle = .round
            if m.style.dashed { dash(p, m.width) }
            p.stroke()
        case .ellipse:
            let p = NSBezierPath(ovalIn: m.box)
            p.lineWidth = m.width
            if m.style.dashed { dash(p, m.width) }
            p.stroke()
        case .arrow:
            drawLine(from: m.start, to: m.end, width: m.width, head: m.style.head, dashed: m.style.dashed)
        case .pen:
            guard m.points.count > 1 else { return }
            let p = NSBezierPath()
            p.move(to: m.points[0])
            for pt in m.points.dropFirst() { p.line(to: pt) }
            p.lineWidth = m.lineWidth
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            if m.style.highlighter {
                // 荧光笔：半透明 + 正片叠底，叠在文字上字还是清楚的
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current?.compositingOperation = .multiply
                p.lineCapStyle = .square
                m.color.withAlphaComponent(0.45).setStroke()
                p.stroke()
                NSGraphicsContext.restoreGraphicsState()
            } else {
                p.stroke()
            }
        case .text:
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: m.fontSize, weight: .semibold),
                .foregroundColor: m.color,
                .shadow: shadow,
            ]
            NSAttributedString(string: m.text, attributes: attrs).draw(at: m.start)
        case .mosaic:
            drawMosaic(m.box, source: source, imageSize: imageSize)
        case .counter:
            let r = 9 + m.width * 2
            let circle = NSRect(x: m.start.x - r, y: m.start.y - r, width: r * 2, height: r * 2)
            NSBezierPath(ovalIn: circle).fill()
            NSColor.white.setStroke()
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2
            ring.stroke()
            let textColor: NSColor = (m.color == .white || m.color == .systemYellow) ? .black : .white
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: r * 1.1, weight: .bold),
                .foregroundColor: textColor,
            ]
            let s = NSAttributedString(string: "\(m.number)", attributes: attrs)
            let sz = s.size()
            s.draw(at: NSPoint(x: m.start.x - sz.width / 2, y: m.start.y - sz.height / 2))
        }
    }

    /// 虚线：线段长短随粗细变化
    private static func dash(_ p: NSBezierPath, _ w: CGFloat) {
        p.setLineDash([max(6, w * 3), max(4, w * 2)], count: 2, phase: 0)
        p.lineCapStyle = .butt
    }

    /// 线条：可选两端箭头、虚线
    private static func drawLine(from a: CGPoint, to b: CGPoint, width: CGFloat, head: ArrowHead, dashed: Bool) {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len > 1 else { return }
        let ux = dx / len, uy = dy / len
        let heads = head == .both ? 2 : (head == .end ? 1 : 0)
        let headLen = heads == 0 ? 0 : min(len / CGFloat(heads), max(14, width * 4.5))
        let headHalf = headLen * 0.55
        // 杆子两端缩到箭头底部（多留 1 点，和箭头接上）
        let endInset = head == .none ? 0 : headLen - 1
        let startInset = head == .both ? headLen - 1 : 0
        let shaft = NSBezierPath()
        shaft.move(to: CGPoint(x: a.x + ux * startInset, y: a.y + uy * startInset))
        shaft.line(to: CGPoint(x: b.x - ux * endInset, y: b.y - uy * endInset))
        shaft.lineWidth = width
        shaft.lineCapStyle = .round
        if dashed { dash(shaft, width) }
        shaft.stroke()
        func tip(at t: CGPoint, ux: CGFloat, uy: CGFloat) {
            let base = CGPoint(x: t.x - ux * headLen, y: t.y - uy * headLen)
            let h = NSBezierPath()
            h.move(to: t)
            h.line(to: CGPoint(x: base.x - uy * headHalf, y: base.y + ux * headHalf))
            h.line(to: CGPoint(x: base.x + uy * headHalf, y: base.y - ux * headHalf))
            h.close()
            h.fill()
        }
        if heads >= 1 { tip(at: b, ux: ux, uy: uy) }
        if heads == 2 { tip(at: a, ux: -ux, uy: -uy) }
    }

    private static func drawMosaic(_ rect: CGRect, source: CGImage, imageSize: CGSize) {
        let px = CGFloat(source.width) / imageSize.width
        let crop = CGRect(x: rect.minX * px, y: rect.minY * px, width: rect.width * px, height: rect.height * px).integral
        guard crop.width >= 2, crop.height >= 2, let piece = source.cropping(to: crop) else { return }
        let block = max(6, 10 * px)
        let w = max(1, Int(crop.width / block)), h = max(1, Int(crop.height / block))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.interpolationQuality = .medium
        ctx.draw(piece, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage() else { return }
        let g = NSGraphicsContext.current
        let old = g?.imageInterpolation
        g?.imageInterpolation = .none
        let drawRect = CGRect(x: crop.minX / px, y: crop.minY / px, width: crop.width / px, height: crop.height / px)
        NSImage(cgImage: small, size: drawRect.size)
            .draw(in: drawRect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        if let old { g?.imageInterpolation = old }
    }

    /// 导出成原始分辨率的 PNG；crop 为要导出的范围（图片点坐标），默认整张
    static func renderPNG(source: CGImage, imageSize: CGSize, marks: [Mark], crop: CGRect? = nil) -> Data? {
        let px = CGFloat(source.width) / imageSize.width
        let area = (crop ?? CGRect(origin: .zero, size: imageSize)).intersection(CGRect(origin: .zero, size: imageSize))
        let pixelArea = CGRect(x: area.minX * px, y: area.minY * px, width: area.width * px, height: area.height * px).integral
        let pw = Int(pixelArea.width), ph = Int(pixelArea.height)
        guard pw > 0, ph > 0,
              let cg = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: source.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        cg.translateBy(x: 0, y: CGFloat(ph))
        cg.scaleBy(x: px, y: -px)
        cg.translateBy(x: -pixelArea.minX / px, y: -pixelArea.minY / px)
        let ctx = NSGraphicsContext(cgContext: cg, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        NSImage(cgImage: source, size: imageSize)
            .draw(in: CGRect(origin: .zero, size: imageSize), from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        for m in marks { draw(m, source: source, imageSize: imageSize) }
        NSGraphicsContext.restoreGraphicsState()
        guard let out = cg.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: out)
        rep.size = CGSize(width: CGFloat(pw) / px, height: CGFloat(ph) / px) // 保留 Retina 的 144 DPI 信息
        return rep.representation(using: .png, properties: [:])
    }
}

// MARK: - 画布

class CanvasView: NSView, NSTextFieldDelegate {
    private(set) var source: CGImage
    private(set) var imageSize: CGSize
    private var nsImage: NSImage
    var marks: [Mark] = [] { didSet { needsDisplay = true; onChange?() } }

    /// 换底图（尺寸不变）：单独截窗口后，用干净的窗口画面替换冻结画面里那一块
    func replaceImage(_ cg: CGImage) {
        source = cg
        nsImage = NSImage(cgImage: cg, size: imageSize)
        needsDisplay = true
    }
    var tool: Tool? = .arrow             // nil：不画新标注（全屏选区里用来调整选区，但仍可选中已有标注）
    var fitsToBounds = true              // false：图片按 1:1 铺满视图（全屏选区）
    var allowedRect: CGRect?             // 标注只能画在这个范围内（图片坐标）
    var color: NSColor = .systemRed
    var width: CGFloat = 4
    var style = MarkStyle()               // 新画的标注用的样式（虚线、线头、荧光笔）
    var onChange: (() -> Void)?
    var onCommand: ((String) -> Void)?
    /// 选中的标注变了（参数是选中的标注，nil 表示取消选中），用来同步工具栏的颜色和粗细
    var onSelectionChange: ((Mark?) -> Void)?
    private var current: Mark?
    private var textField: NSTextField?
    private var textPoint: CGPoint = .zero
    private var editingTextIndex: Int?   // 双击改文字时，正在改的是哪个标注

    // 选中与拖动
    private(set) var selectedIndex: Int? { didSet { needsDisplay = true; onSelectionChange?(selectedMark) } }
    var selectedMark: Mark? { selectedIndex.flatMap { marks.indices.contains($0) ? marks[$0] : nil } }
    private enum Drag { case move(start: CGPoint, original: Mark), handle(Int, original: Mark) }
    private var drag: Drag?
    private var dragPushedUndo = false

    // 撤销：每次改动前存一份；裁剪时连底图一起存
    private struct UndoState { var marks: [Mark]; var image: (CGImage, CGSize)? = nil }
    private var undoStack: [UndoState] = []

    // 裁剪（编辑器用）：非 nil 表示正在裁剪，值是裁剪框（图片坐标）
    private(set) var cropRect: CGRect? { didSet { needsDisplay = true } }
    var onCropChange: ((Bool) -> Void)?
    private enum CropDrag { case handle(Int, original: CGRect), move(start: CGPoint, original: CGRect), new(start: CGPoint) }
    private var cropDrag: CropDrag?

    init(image: NSImage) {
        var r = CGRect(origin: .zero, size: image.size)
        source = image.cgImage(forProposedRect: &r, context: nil, hints: nil)!
        imageSize = image.size
        nsImage = image
        super.init(frame: .zero)
    }

    init(cgImage: CGImage, size: CGSize) {
        source = cgImage
        imageSize = size
        nsImage = NSImage(cgImage: cgImage, size: size)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var imageRect: CGRect {
        if !fitsToBounds { return CGRect(origin: .zero, size: imageSize) }
        let pad: CGFloat = 16
        let avail = bounds.insetBy(dx: pad, dy: pad)
        let s = min(avail.width / imageSize.width, avail.height / imageSize.height, 1)
        let w = imageSize.width * s, h = imageSize.height * s
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }
    var scale: CGFloat { imageRect.width / imageSize.width }

    func toImage(_ p: NSPoint) -> CGPoint {
        let r = imageRect
        let x = (p.x - r.minX) / scale, y = (p.y - r.minY) / scale
        let limit = allowedRect ?? CGRect(origin: .zero, size: imageSize)
        return CGPoint(x: min(max(x, limit.minX), limit.maxX), y: min(max(y, limit.minY), limit.maxY))
    }

    /// 不夹到范围内的图片坐标（命中检测用）
    private func toImageRaw(_ p: NSPoint) -> CGPoint {
        let r = imageRect
        return CGPoint(x: (p.x - r.minX) / scale, y: (p.y - r.minY) / scale)
    }

    // MARK: 改动与撤销

    /// 所有对 marks 的改动都走这里，先存一份用于撤销
    func mutate(_ change: (inout [Mark]) -> Void) {
        undoStack.append(UndoState(marks: marks))
        if undoStack.count > 200 { undoStack.removeFirst() }
        change(&marks)
    }

    func undo() {
        if cropRect != nil { cancelCrop(); return }
        guard let prev = undoStack.popLast() else { return }
        selectedIndex = nil
        if let (img, size) = prev.image { setImage(img, size: size) }
        marks = prev.marks
    }

    private func setImage(_ cg: CGImage, size: CGSize) {
        source = cg
        imageSize = size
        nsImage = NSImage(cgImage: cg, size: size)
        needsDisplay = true
    }

    // MARK: 裁剪

    func beginCrop() {
        guard cropRect == nil else { return }
        deselect()
        window?.makeFirstResponder(self)
        cropRect = CGRect(origin: .zero, size: imageSize)
        onCropChange?(true)
    }

    func cancelCrop() {
        guard cropRect != nil else { return }
        cropRect = nil
        cropDrag = nil
        onCropChange?(false)
    }

    /// 按裁剪框裁底图（按像素取整），标注跟着平移；可撤销
    func applyCrop() {
        guard let r = cropRect else { return }
        cropRect = nil
        cropDrag = nil
        onCropChange?(false)
        let full = CGRect(origin: .zero, size: imageSize)
        guard r.width >= 1, r.height >= 1, r.integral != full.integral else { return }
        let px = CGFloat(source.width) / imageSize.width
        let pr = CGRect(x: r.minX * px, y: r.minY * px, width: r.width * px, height: r.height * px).integral
            .intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard let cut = source.cropping(to: pr) else { return }
        let origin = CGPoint(x: pr.minX / px, y: pr.minY / px)
        undoStack.append(UndoState(marks: marks, image: (source, imageSize)))
        setImage(cut, size: CGSize(width: pr.width / px, height: pr.height / px))
        marks = marks.map { m in
            var m = m
            m.points = m.points.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }
            return m
        }
    }

    /// 裁剪框的 8 个调整点：四角（左上、右上、右下、左下）+ 四边中点（上、右、下、左）
    private static func cropHandles(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY),
         CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
    }

    private func cropMouseDown(_ p: CGPoint) {
        guard let r = cropRect else { return }
        let tol = 9 / scale
        if let h = Self.cropHandles(r).firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= tol }) {
            cropDrag = .handle(h, original: r)
        } else if r.contains(p) {
            cropDrag = .move(start: p, original: r)
        } else {
            cropDrag = .new(start: clampToImage(p))
        }
    }

    private func clampToImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), imageSize.width), y: min(max(p.y, 0), imageSize.height))
    }

    private func cropMouseDragged(_ raw: CGPoint) {
        guard let d = cropDrag else { return }
        let p = clampToImage(raw), minSide: CGFloat = 8
        switch d {
        case .new(let start):
            cropRect = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
        case .move(let start, let o):
            let dx = min(max(raw.x - start.x, -o.minX), imageSize.width - o.maxX)
            let dy = min(max(raw.y - start.y, -o.minY), imageSize.height - o.maxY)
            cropRect = o.offsetBy(dx: dx, dy: dy)
        case .handle(let h, let o):
            var minX = o.minX, minY = o.minY, maxX = o.maxX, maxY = o.maxY
            if [0, 3, 7].contains(h) { minX = min(p.x, maxX - minSide) }
            if [1, 2, 5].contains(h) { maxX = max(p.x, minX + minSide) }
            if [0, 1, 4].contains(h) { minY = min(p.y, maxY - minSide) }
            if [2, 3, 6].contains(h) { maxY = max(p.y, minY + minSide) }
            cropRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }

    private func drawCrop(_ r: CGRect) {
        let px = 1 / scale
        let full = NSBezierPath(rect: CGRect(origin: .zero, size: imageSize))
        full.append(NSBezierPath(rect: r))
        full.windingRule = .evenOdd
        NSColor(white: 0, alpha: 0.5).setFill()
        full.fill()
        // 三分线
        let thirds = NSBezierPath()
        for i in 1...2 {
            let x = r.minX + r.width * CGFloat(i) / 3, y = r.minY + r.height * CGFloat(i) / 3
            thirds.move(to: CGPoint(x: x, y: r.minY)); thirds.line(to: CGPoint(x: x, y: r.maxY))
            thirds.move(to: CGPoint(x: r.minX, y: y)); thirds.line(to: CGPoint(x: r.maxX, y: y))
        }
        thirds.lineWidth = px
        NSColor(white: 1, alpha: 0.45).setStroke(); thirds.stroke()
        let border = NSBezierPath(rect: r)
        border.lineWidth = 1.5 * px
        NSColor.white.setStroke(); border.stroke()
        for (i, h) in Self.cropHandles(r).enumerated() {
            let d = (i < 4 ? 10 : 8) * px
            let c = NSBezierPath(rect: CGRect(x: h.x - d / 2, y: h.y - d / 2, width: d, height: d))
            NSColor.white.setFill(); c.fill()
            c.lineWidth = px
            NSColor(white: 0, alpha: 0.4).setStroke(); c.stroke()
        }
        // 尺寸标签（像素）
        let pxScale = CGFloat(source.width) / imageSize.width
        let label = "\(Int((r.width * pxScale).rounded())) × \(Int((r.height * pxScale).rounded()))　回车确认 · Esc 取消"
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11 * px, weight: .medium), .foregroundColor: NSColor.white]
        let str = NSAttributedString(string: label, attributes: a)
        let sz = str.size()
        var o = CGPoint(x: r.minX, y: r.minY - sz.height - 8 * px)
        if o.y < 0 { o.y = r.minY + 6 * px; o.x += 6 * px }
        let bg = NSBezierPath(roundedRect: CGRect(x: o.x - 4 * px, y: o.y - 2 * px, width: sz.width + 8 * px, height: sz.height + 4 * px),
                              xRadius: 4 * px, yRadius: 4 * px)
        NSColor(white: 0, alpha: 0.65).setFill(); bg.fill()
        str.draw(at: o)
    }

    func deselect() { if selectedIndex != nil { selectedIndex = nil } }
    func markIndexSelectForTest(_ i: Int) { selectedIndex = i }
    func debugSetCrop(_ r: CGRect) { cropRect = r }

    func deleteSelected() {
        guard let i = selectedIndex, marks.indices.contains(i) else { return }
        selectedIndex = nil
        mutate { $0.remove(at: i) }
    }

    /// 工具栏改颜色：记为默认，同时改到选中的标注上
    func applyColor(_ c: NSColor) {
        color = c
        if let i = selectedIndex, marks.indices.contains(i), marks[i].tool != .mosaic { mutate { $0[i].color = c } }
    }

    /// 工具栏改粗细：记为默认，同时改到选中的标注上（文字、序号跟着变大小）
    func applyWidth(_ w: CGFloat) {
        width = w
        if let i = selectedIndex, marks.indices.contains(i), marks[i].tool != .mosaic { mutate { $0[i].width = w } }
    }

    /// 工具栏改样式：记为默认，同时改到选中的标注上（只改它支持的那项）
    func applyStyle(_ change: (inout MarkStyle) -> Void) {
        change(&style)
        guard let i = selectedIndex, marks.indices.contains(i) else { return }
        var st = marks[i].style
        change(&st)
        let t = marks[i].tool
        if !t.supportsDash { st.dashed = marks[i].style.dashed }
        if t != .arrow { st.head = marks[i].style.head }
        if t != .pen { st.highlighter = marks[i].style.highlighter }
        if st != marks[i].style { mutate { $0[i].style = st } }
    }

    /// 样式行该按哪个工具显示：有选中的标注就看它，否则看当前工具
    var styleTool: Tool? { selectedMark?.tool ?? tool }
    /// 样式行该显示的样式
    var shownStyle: MarkStyle { selectedMark?.style ?? style }

    // MARK: 命中检测

    /// 鼠标点到的标注（从最上面往下找）
    func markIndex(at p: CGPoint) -> Int? {
        let tol = max(6 / scale, 0)
        for i in marks.indices.reversed() where Self.hit(marks[i], p, tol: tol) { return i }
        return nil
    }

    static func hit(_ m: Mark, _ p: CGPoint, tol: CGFloat) -> Bool {
        let t = tol + m.lineWidth / 2
        switch m.tool {
        case .rect:
            let outer = m.box.insetBy(dx: -t, dy: -t), inner = m.box.insetBy(dx: t, dy: t)
            return outer.contains(p) && !(inner.width > 0 && inner.height > 0 && inner.contains(p))
        case .ellipse:
            let b = m.box
            let rx = max(b.width / 2, 1), ry = max(b.height / 2, 1)
            let d = hypot((p.x - b.midX) / rx, (p.y - b.midY) / ry)
            return abs(d - 1) * min(rx, ry) < t
        case .arrow:
            return distance(p, m.start, m.end) < t + 2
        case .pen:
            return zip(m.points, m.points.dropFirst()).contains { distance(p, $0, $1) < t }
        case .text:
            return textBox(m).insetBy(dx: -tol, dy: -tol).contains(p)
        case .mosaic:
            return m.box.insetBy(dx: -tol, dy: -tol).contains(p)
        case .counter:
            return hypot(p.x - m.start.x, p.y - m.start.y) < 9 + m.width * 2 + tol
        }
    }

    private static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    static func textBox(_ m: Mark) -> CGRect {
        let sz = NSAttributedString(string: m.text, attributes: [.font: NSFont.systemFont(ofSize: m.fontSize, weight: .semibold)]).size()
        return CGRect(origin: m.start, size: sz)
    }

    /// 选中框（图片坐标）
    static func bounds(of m: Mark) -> CGRect {
        switch m.tool {
        case .rect, .ellipse, .mosaic: return m.box
        case .arrow: return CGRect(x: min(m.start.x, m.end.x), y: min(m.start.y, m.end.y),
                                   width: abs(m.end.x - m.start.x), height: abs(m.end.y - m.start.y))
        case .pen:
            let xs = m.points.map(\.x), ys = m.points.map(\.y)
            return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
        case .text: return textBox(m)
        case .counter:
            let r = 9 + m.width * 2
            return CGRect(x: m.start.x - r, y: m.start.y - r, width: r * 2, height: r * 2)
        }
    }

    /// 可拖的调整点（图片坐标）：箭头两端；矩形 / 椭圆 / 马赛克四个角（左上、右上、右下、左下）
    static func handles(of m: Mark) -> [CGPoint] {
        switch m.tool {
        case .arrow: return [m.start, m.end]
        case .rect, .ellipse, .mosaic:
            let b = m.box
            return [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY)]
        default: return []
        }
    }

    private func handleIndex(at p: CGPoint) -> Int? {
        guard let m = selectedMark else { return nil }
        let r = 7 / scale
        return Self.handles(of: m).firstIndex { hypot($0.x - p.x, $0.y - p.y) <= r }
    }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.16, alpha: 1).setFill()
        bounds.fill()
        let r = imageRect
        nsImage.draw(in: r, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform()
        t.translateX(by: r.minX, yBy: r.minY)
        t.scale(by: scale)
        t.concat()
        NSBezierPath(rect: allowedRect ?? CGRect(origin: .zero, size: imageSize)).addClip()
        for (i, m) in marks.enumerated() where i != editingTextIndex { Renderer.draw(m, source: source, imageSize: imageSize) }
        if let c = current { Renderer.draw(c, source: source, imageSize: imageSize) }
        if let m = selectedMark { drawSelection(m) }
        if let c = cropRect { drawCrop(c) }
        NSGraphicsContext.restoreGraphicsState()
    }

    /// 选中效果：虚线框 + 白色调整点（线宽按屏幕像素算，不随缩放变粗变细）
    private func drawSelection(_ m: Mark) {
        let px = 1 / scale
        let box = Self.bounds(of: m).insetBy(dx: -(m.lineWidth / 2 + 4 * px), dy: -(m.lineWidth / 2 + 4 * px))
        let dash = NSBezierPath(rect: box)
        dash.lineWidth = 1 * px
        dash.setLineDash([4 * px, 3 * px], count: 2, phase: 0)
        NSColor.white.setStroke(); dash.stroke()
        dash.setLineDash([4 * px, 3 * px], count: 2, phase: 4 * px)
        NSColor.controlAccentColor.setStroke(); dash.stroke()
        for h in Self.handles(of: m) {
            let d = 9 * px
            let c = NSBezierPath(ovalIn: CGRect(x: h.x - d / 2, y: h.y - d / 2, width: d, height: d))
            NSColor.white.setFill(); c.fill()
            c.lineWidth = 1.5 * px
            NSColor.controlAccentColor.setStroke(); c.stroke()
        }
    }

    // MARK: 鼠标

    /// 先看是不是点在已有标注上：是就选中 / 开始拖动，返回 true
    func beginMarkInteraction(_ event: NSEvent) -> Bool {
        let raw = toImageRaw(convert(event.locationInWindow, from: nil))
        if let h = handleIndex(at: raw), let m = selectedMark {
            drag = .handle(h, original: m)
            dragPushedUndo = false
            return true
        }
        if let i = markIndex(at: raw) {
            if event.clickCount == 2, marks[i].tool == .text { editText(at: i); return true }
            selectedIndex = i
            drag = .move(start: raw, original: marks[i])
            dragPushedUndo = false
            return true
        }
        return false
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self) // 结束正在输入的文字
        if cropRect != nil {
            cropMouseDown(toImageRaw(convert(event.locationInWindow, from: nil)))
            if event.clickCount == 2 { applyCrop() }   // 双击确认
            return
        }
        if beginMarkInteraction(event) { return }
        deselect()
        guard let tool else { return }
        let p = toImage(convert(event.locationInWindow, from: nil))
        switch tool {
        case .text:
            beginText(at: p)
        case .counter:
            let n = (marks.filter { $0.tool == .counter }.map(\.number).max() ?? 0) + 1
            mutate { $0.append(Mark(tool: .counter, color: color, width: width, points: [p], number: n)) }
        default:
            current = Mark(tool: tool, color: color, width: width, points: [p, p], style: style)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if cropRect != nil { cropMouseDragged(toImageRaw(convert(event.locationInWindow, from: nil))); return }
        if let d = drag, let i = selectedIndex, marks.indices.contains(i) {
            let raw = toImageRaw(convert(event.locationInWindow, from: nil))
            let limit = allowedRect ?? CGRect(origin: .zero, size: imageSize)
            func clamp(_ p: CGPoint) -> CGPoint { CGPoint(x: min(max(p.x, limit.minX), limit.maxX), y: min(max(p.y, limit.minY), limit.maxY)) }
            var m: Mark
            switch d {
            case .move(let start, let original):
                m = original
                let dx = raw.x - start.x, dy = raw.y - start.y
                m.points = original.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            case .handle(let h, let original):
                m = original
                let p = clamp(raw)
                if original.tool == .arrow {
                    m.points = h == 0 ? [p, original.end] : [original.start, p]
                } else {
                    // 对角固定，拖的这个角跟着鼠标
                    let corners = Self.handles(of: original)
                    m.points = [corners[(h + 2) % 4], p]
                }
            }
            if !dragPushedUndo { undoStack.append(UndoState(marks: marks)); dragPushedUndo = true }
            marks[i] = m
            return
        }
        guard current != nil, let tool else { return }
        var p = toImage(convert(event.locationInWindow, from: nil))
        if event.modifierFlags.contains(.shift), let s = current?.start {
            switch tool {
            case .rect, .ellipse, .mosaic: // 正方形 / 正圆
                let d = max(abs(p.x - s.x), abs(p.y - s.y))
                p = CGPoint(x: s.x + (p.x < s.x ? -d : d), y: s.y + (p.y < s.y ? -d : d))
            case .arrow: // 锁定 45° 角
                let a = atan2(p.y - s.y, p.x - s.x), step = CGFloat.pi / 4
                let len = hypot(p.x - s.x, p.y - s.y), snapped = (a / step).rounded() * step
                p = CGPoint(x: s.x + cos(snapped) * len, y: s.y + sin(snapped) * len)
            default: break
            }
        }
        if tool == .pen { current?.points.append(p) } else { current?.points[1] = p }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if cropRect != nil {
            cropDrag = nil
            // 点一下没拖出框：恢复成整张
            if let r = cropRect, r.width < 2 || r.height < 2 { cropRect = CGRect(origin: .zero, size: imageSize) }
            return
        }
        if drag != nil { drag = nil; return }
        guard let c = current else { return }
        current = nil
        let tiny = c.tool == .pen ? c.points.count < 2 : hypot(c.end.x - c.start.x, c.end.y - c.start.y) < 3
        if !tiny { mutate { $0.append(c) } } else { needsDisplay = true }
    }

    // MARK: 文字
    func beginText(at p: CGPoint, initial: String = "") {
        textPoint = p
        let r = imageRect
        let font = NSFont.systemFont(ofSize: (10 + width * 3) * scale, weight: .semibold)
        let tf = NSTextField(frame: NSRect(x: r.minX + p.x * scale - 3, y: r.minY + p.y * scale - 2,
                                           width: 240, height: font.boundingRectForFont.height + 6))
        tf.font = font
        tf.textColor = color
        tf.stringValue = initial
        tf.drawsBackground = true
        tf.backgroundColor = NSColor.black.withAlphaComponent(0.25)
        tf.isBordered = false
        tf.focusRingType = .none
        tf.placeholderString = "输入文字，回车确认"
        tf.delegate = self
        addSubview(tf)
        window?.makeFirstResponder(tf)
        textField = tf
        if !initial.isEmpty { controlTextDidChange(Notification(name: NSControl.textDidChangeNotification)) }
    }

    /// 双击文字标注：用原来的颜色、大小重新编辑
    private func editText(at i: Int) {
        let m = marks[i]
        selectedIndex = nil
        editingTextIndex = i
        color = m.color
        width = m.width
        onSelectionChange?(m)
        needsDisplay = true
        beginText(at: m.start, initial: m.text)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let tf = textField else { return }
        textField = nil
        let s = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        tf.removeFromSuperview()
        if let i = editingTextIndex, marks.indices.contains(i) {
            editingTextIndex = nil
            if s.isEmpty { mutate { $0.remove(at: i) } }
            else if s != marks[i].text { mutate { $0[i].text = s }; selectedIndex = i }
            else { needsDisplay = true; selectedIndex = i }
        } else if !s.isEmpty {
            mutate { $0.append(Mark(tool: .text, color: color, width: width, points: [textPoint], text: s)) }
        }
        window?.makeFirstResponder(self)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let tf = textField else { return }
        tf.sizeToFit()
        tf.frame.size.width = max(240, tf.frame.width + 20)
    }

    // MARK: 键盘
    override func keyDown(with event: NSEvent) {
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let cmd = event.modifierFlags.contains(.command)
        if cropRect != nil, !cmd {
            switch event.keyCode {
            case 36, 76: applyCrop()     // 回车：确认裁剪
            case 53: cancelCrop()        // Esc：取消裁剪
            default: break               // 裁剪时其他键不切工具
            }
            return
        }
        if cmd {
            switch chars {
            case "z": undo()
            case "c": onCommand?("copy")
            case "s": onCommand?("save")
            case "w": onCommand?("close")
            default: super.keyDown(with: event)
            }
            return
        }
        switch event.keyCode {
        case 53:                                       // Esc：先取消选中，再关闭
            if selectedIndex != nil { deselect() } else { onCommand?("close") }
        case 36, 76: onCommand?("done")                // 回车
        case 51, 117:                                  // Delete：删选中的；没选中就撤销上一步
            if selectedIndex != nil { deleteSelected() } else { undo() }
        case 123, 124, 125, 126:                       // 方向键：微移选中的标注
            guard let i = selectedIndex, marks.indices.contains(i) else { super.keyDown(with: event); return }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let d: CGPoint = [123: CGPoint(x: -step, y: 0), 124: CGPoint(x: step, y: 0),
                              125: CGPoint(x: 0, y: step), 126: CGPoint(x: 0, y: -step)][event.keyCode]!
            mutate { $0[i].points = $0[i].points.map { CGPoint(x: $0.x + d.x, y: $0.y + d.y) } }
        default:
            // L / H：线条、画笔的变体（直线、荧光笔）；A / P 切回箭头、普通画笔
            let variants: [String: (Tool, (inout MarkStyle) -> Void)] = [
                "a": (.arrow, { if $0.head == .none { $0.head = .end } }),
                "l": (.arrow, { $0.head = .none }),
                "p": (.pen, { $0.highlighter = false }),
                "h": (.pen, { $0.highlighter = true }),
            ]
            if let (t, change) = variants[chars] {
                change(&style)
                if tool == t { onCommand?("style") } else { onCommand?("tool:\(t.rawValue)") }
            } else if let t = Tool.allCases.first(where: { $0.key == chars }) {
                onCommand?("tool:\(t.rawValue)")
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        keyDown(with: event)
        return true
    }

    func renderPNG() -> Data? { Renderer.renderPNG(source: source, imageSize: imageSize, marks: marks) }
}

// MARK: - 编辑窗口

final class EditorWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [EditorWindowController] = []
    private let url: URL
    private var canvas: CanvasView!
    private var toolControl: NSSegmentedControl!
    private var colorControl: NSSegmentedControl!
    private var widthControl: NSSegmentedControl!
    private var headControl: NSSegmentedControl!     // 线条：直线 / 箭头 / 双箭头
    private var penControl: NSSegmentedControl!      // 画笔：普通 / 荧光笔
    private var dashControl: NSSegmentedControl!     // 矩形、椭圆、线条：实线 / 虚线
    private var cropButton: NSButton!
    private var saved = true

    private static let colors: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .black, .white]
    private static let widths: [CGFloat] = [2, 4, 7]

    static func open(url: URL) {
        guard let image = NSImage(contentsOf: url) else { NSSound.beep(); return }
        let c = EditorWindowController(url: url, image: image)
        open.append(c)
        NSApp.activate(ignoringOtherApps: true)
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
        c.window?.makeFirstResponder(c.canvas)
    }

    init(url: URL, image: NSImage) {
        self.url = url
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        let barH: CGFloat = 44
        let s = min(1, (vf.width * 0.85 - 32) / image.size.width, (vf.height * 0.85 - barH - 32) / image.size.height)
        let w = max(900, image.size.width * s + 32), h = max(320, image.size.height * s + 32 + barH)
        let win = NSWindow(contentRect: NSRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h),
                           styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.title = url.lastPathComponent      // 用于窗口菜单 / 调度中心，标题栏里不显示
        win.titleVisibility = .hidden          // 工具栏占了标题栏，显示标题会和工具叠在一起
        win.titlebarAppearsTransparent = true
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 900, height: 300)
        super.init(window: win)
        win.delegate = self
        build(image: image, barHeight: barH)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build(image: NSImage, barHeight: CGFloat) {
        guard let content = window?.contentView else { return }
        canvas = CanvasView(image: image)
        canvas.onChange = { [weak self] in self?.saved = false }
        canvas.onSelectionChange = { [weak self] m in self?.syncStyle(to: m) }
        canvas.onCommand = { [weak self] cmd in self?.handle(cmd) }

        toolControl = NSSegmentedControl(images: Tool.allCases.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.name)! },
                                         trackingMode: .selectOne, target: self, action: #selector(toolChanged))
        for t in Tool.allCases { toolControl.setToolTip(t.name, forSegment: t.rawValue) }
        toolControl.selectedSegment = Tool.arrow.rawValue
        canvas.tool = .arrow

        colorControl = NSSegmentedControl(images: Self.colors.map(Self.swatch), trackingMode: .selectOne,
                                          target: self, action: #selector(colorChanged))
        colorControl.selectedSegment = 0

        widthControl = NSSegmentedControl(labels: ["细", "中", "粗"], trackingMode: .selectOne,
                                              target: self, action: #selector(widthChanged(_:)))
        widthControl.selectedSegment = 1

        headControl = NSSegmentedControl(images: ArrowHead.allCases.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.name)! },
                                         trackingMode: .selectOne, target: self, action: #selector(headChanged))
        for h in ArrowHead.allCases { headControl.setToolTip(h.name, forSegment: h.rawValue) }
        penControl = NSSegmentedControl(images: ["scribble", "highlighter"].map { NSImage(systemSymbolName: $0, accessibilityDescription: nil)! },
                                        trackingMode: .selectOne, target: self, action: #selector(penChanged))
        penControl.setToolTip("普通画笔 (P)", forSegment: 0)
        penControl.setToolTip("荧光笔 (H)：半透明，叠在文字上字还看得清", forSegment: 1)
        dashControl = NSSegmentedControl(images: [Self.lineIcon(dashed: false), Self.lineIcon(dashed: true)],
                                         trackingMode: .selectOne, target: self, action: #selector(dashChanged))
        dashControl.setToolTip("实线", forSegment: 0)
        dashControl.setToolTip("虚线", forSegment: 1)

        func button(_ title: String, _ symbol: String, _ action: Selector, primary: Bool = false) -> NSButton {
            let b = NSButton(title: title, image: NSImage(systemSymbolName: symbol, accessibilityDescription: title)!, target: self, action: action)
            b.imagePosition = .imageLeading
            if primary { b.keyEquivalent = "" ; b.bezelColor = .controlAccentColor }
            return b
        }
        cropButton = button("裁剪", "crop", #selector(cropTapped))
        cropButton.toolTip = "裁剪：拖边和角调整，回车或双击确认，Esc 取消"
        canvas.onCropChange = { [weak self] on in
            guard let self else { return }
            self.cropButton.title = on ? "确认裁剪" : "裁剪"
            self.cropButton.bezelColor = on ? .controlAccentColor : nil
            self.toolControl.isEnabled = !on
        }
        let undo = button("撤销", "arrow.uturn.backward", #selector(undoTapped))
        let pin = button("钉住", "pin", #selector(pinTapped))
        let copy = button("复制", "doc.on.doc", #selector(copyTapped))
        // 工具栏放不下文字了：这三个只留图标
        for b in [undo, pin, copy] { b.toolTip = b.title; b.title = ""; b.imagePosition = .imageOnly }
        let done = button("完成", "checkmark", #selector(doneTapped), primary: true)
        done.toolTip = "保存、复制，并回到右下角缩略图（回车）"

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [toolControl, headControl, penControl, dashControl, colorControl, widthControl, spacer, cropButton, undo, pin, copy, done])
        bar.toolTip = url.lastPathComponent
        bar.spacing = 10
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 80, bottom: 0, right: 12) // 左边让出红绿灯
        bar.translatesAutoresizingMaskIntoConstraints = false
        canvas.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bar)
        content.addSubview(canvas)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: barHeight),
            canvas.topAnchor.constraint(equalTo: bar.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        saved = true
        updateStyleUI()
    }

    /// 实线 / 虚线图标
    static func lineIcon(dashed: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 14), flipped: false) { r in
            let p = NSBezierPath()
            p.move(to: NSPoint(x: 1, y: r.midY)); p.line(to: NSPoint(x: r.maxX - 1, y: r.midY))
            p.lineWidth = 2
            if dashed { p.setLineDash([4, 2.5], count: 2, phase: 0) }
            NSColor.black.setStroke(); p.stroke()
            return true
        }
        img.isTemplate = true
        return img
    }

    /// 按当前工具（或选中的标注）显示对应的样式选项
    private func updateStyleUI() {
        let t = canvas.styleTool, st = canvas.shownStyle
        headControl.isHidden = t != .arrow
        penControl.isHidden = t != .pen
        dashControl.isHidden = !(t?.supportsDash ?? false)
        headControl.selectedSegment = st.head.rawValue
        penControl.selectedSegment = st.highlighter ? 1 : 0
        dashControl.selectedSegment = st.dashed ? 1 : 0
    }

    @objc private func headChanged() {
        let h = ArrowHead(rawValue: headControl.selectedSegment) ?? .end
        canvas.applyStyle { $0.head = h }; focusCanvas()
    }
    @objc private func penChanged() {
        let on = penControl.selectedSegment == 1
        canvas.applyStyle { $0.highlighter = on }; focusCanvas()
    }
    @objc private func dashChanged() {
        let on = dashControl.selectedSegment == 1
        canvas.applyStyle { $0.dashed = on }; focusCanvas()
    }

    private static func swatch(_ c: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
            c.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
            NSColor.gray.setStroke()
            NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).stroke()
            return true
        }
    }

    @objc private func toolChanged() {
        canvas.tool = Tool(rawValue: toolControl.selectedSegment) ?? .arrow
        canvas.deselect()
        updateStyleUI()
        focusCanvas()
    }
    // 改颜色 / 粗细：有选中的标注就直接改它
    @objc private func colorChanged() { canvas.applyColor(Self.colors[colorControl.selectedSegment]); focusCanvas() }
    @objc private func widthChanged(_ s: NSSegmentedControl) { canvas.applyWidth(Self.widths[s.selectedSegment]); focusCanvas() }

    /// 选中某个标注时，工具栏显示它的颜色和粗细
    private func syncStyle(to m: Mark?) {
        updateStyleUI()
        guard let m else { return }
        if let i = Self.colors.firstIndex(of: m.color) { colorControl.selectedSegment = i }
        if let i = Self.widths.firstIndex(of: m.width) { widthControl.selectedSegment = i }
    }
    @objc private func undoTapped() { canvas.undo(); focusCanvas() }
    @objc private func cropTapped() {
        if canvas.cropRect == nil { canvas.beginCrop() } else { canvas.applyCrop() }
        focusCanvas()
    }
    @objc private func copyTapped() { handle("copy") }
    @objc private func doneTapped() { handle("done") }
    @objc private func pinTapped() {
        canvas.applyCrop()
        guard let data = canvas.renderPNG() else { return }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("shotty-pin-\(UUID().uuidString).png")
        try? data.write(to: tmp)
        PinWindow.pin(url: tmp)
    }
    private func focusCanvas() { window?.makeFirstResponder(canvas) }

    /// 自检用
    func debugHandle(_ cmd: String) { handle(cmd) }
    var debugCanvas: CanvasView { canvas }

    private func handle(_ cmd: String) {
        if ["copy", "save", "done"].contains(cmd) { canvas.applyCrop() }   // 裁剪到一半就导出：先按当前框裁
        switch cmd {
        case "crop": cropTapped()
        case "copy":
            guard let data = canvas.renderPNG() else { return }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(data, forType: .png)
        case "save":
            save()
        case "done":
            guard save() else { return }
            Clipboard.copyFile(url)
            saved = true
            window?.close()
            ThumbnailManager.shared.show(url: url)
        case "close":
            window?.performClose(nil)
        default:
            if cmd.hasPrefix("tool:"), let raw = Int(cmd.dropFirst(5)), let t = Tool(rawValue: raw) {
                toolControl.selectedSegment = raw
                canvas.tool = t
                canvas.deselect()
            }
            updateStyleUI()   // 也处理 "style"（按 L / H 等切换了变体）
        }
    }

    @discardableResult
    private func save() -> Bool {
        guard let data = canvas.renderPNG() else { return false }
        do {
            try data.write(to: url, options: .atomic)
            saved = true
            History.shared.add(url)   // 标注后的版本顶到历史最前面，缩略图刷新
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !saved, !canvas.marks.isEmpty else { return true }
        let a = NSAlert()
        a.messageText = "保存标注吗？"
        a.informativeText = "不保存的话，这次画的标注会丢掉。"
        a.addButton(withTitle: "保存")
        a.addButton(withTitle: "不保存")
        a.addButton(withTitle: "取消")
        switch a.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        EditorWindowController.open.removeAll { $0 === self }
    }
}
