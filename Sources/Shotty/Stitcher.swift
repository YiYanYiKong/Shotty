import AppKit

/// 滚动长截图的拼接：每来一帧（同一块屏幕区域），算出相对上一帧滚动了多少行，只把新露出来的部分接到底下。
/// - 顶部、底部和上一帧一模一样的行当作固定栏（标题栏、底部工具栏），不参与比对，也不重复拼接
/// - 往回滚（向上）的帧忽略；之后再往下滚，仍和最后一次拼接用的帧比，不会重复
/// - 滚太快对不上时照样接上整段，并记一次「可能断开」
final class Stitcher {
    static let sigCols = 64                // 每行取 64 个灰度采样做比对
    static let maxHeight = 40000           // 总高度上限（像素）

    /// 一段：用这帧的 [from, to) 行。裁剪结果缓存起来，预览里同一段始终是同一张图（增量更新靠这个判断）
    private final class Piece {
        let img: CGImage
        var from: Int { didSet { cache = nil } }
        var to: Int { didSet { cache = nil } }
        private var cache: CGImage?
        init(img: CGImage, from: Int, to: Int) { self.img = img; self.from = from; self.to = to }
        var image: CGImage? {
            if from == 0 && to == img.height { return img }
            if cache == nil { cache = img.cropping(to: CGRect(x: 0, y: from, width: img.width, height: to - from)) }
            return cache
        }
    }
    private var pieces: [Piece] = []

    /// 给预览用的快照：已拼的各段 + 最后一帧还没拼的底部
    struct Snapshot {
        let slices: [CGImage]
        let tail: CGImage?
        let outputHeight: Int
        let gaps: Int
        let full: Bool
        let frameWidth: Int
    }

    func snapshot() -> Snapshot {
        var tail: CGImage?
        if let b = base, baseEnd < b.img.height, height < Self.maxHeight {
            tail = b.img.cropping(to: CGRect(x: 0, y: baseEnd, width: b.img.width, height: b.img.height - baseEnd))
        }
        return Snapshot(slices: pieces.compactMap(\.image), tail: tail, outputHeight: outputHeight,
                        gaps: gaps, full: isFull, frameWidth: frameWidth)
    }
    private var base: (img: CGImage, sig: [UInt8])?   // 最后一次拼接用的帧
    private var baseEnd = 0                             // base 帧里已拼到第几行（之后的是底部固定栏或还没确认的内容）
    private var firstFrameTailOpen = true               // 第一帧的底部还没确定是不是固定栏
    private(set) var height = 0
    private(set) var gaps = 0                           // 对不上、可能断开的次数
    private(set) var frameWidth = 0
    /// 悬浮元素（不跟着滚的按钮等）：按屏幕行每 8 行一格投票，被认出 2 次以上才算
    private var floatVotes: [Int] = []
    /// 拼接只到这一行（屏幕坐标）为止；下面有悬浮元素，被挡住的内容等滚上来再拼
    private(set) var floatEnd: Int?
    /// 调试：每帧的 (顶部固定行, 底部固定行, 滚动量, 误差)
    private(set) var debugLog: [String] = []
    var isFull: Bool { height >= Self.maxHeight }
    /// 现在结束的话，输出长图有多高（已拼的 + 最后一帧还没拼的底部）
    var outputHeight: Int { height + (base.map { max(0, $0.img.height - baseEnd) } ?? 0) }

    /// 加一帧；返回是否拼进了新内容
    @discardableResult
    func add(_ img: CGImage) -> Bool {
        let H = img.height
        let sig = Self.signature(img)
        guard let b = base, b.img.height == H, b.img.width == img.width else {
            // 第一帧：整帧先放进去，底部是否是固定栏等第二帧再定
            pieces = [Piece(img: img, from: 0, to: H)]
            base = (img, sig)
            baseEnd = H
            height = H
            frameWidth = img.width
            firstFrameTailOpen = true
            floatVotes = Array(repeating: 0, count: H / 8 + 2)
            floatEnd = nil
            return true
        }
        if isFull { return false }
        let cols = Self.sigCols
        func rowDiff(_ a: [UInt8], _ ra: Int, _ c: [UInt8], _ rc: Int) -> Int {
            var d = 0
            let oa = ra * cols, oc = rc * cols
            for k in 0..<cols { d += abs(Int(a[oa + k]) - Int(c[oc + k])) }
            return d
        }
        let same = cols * 2   // 每个采样平均差 ≤ 2 算相同

        // 1. 上下和上一帧完全相同的行：固定栏
        var top = 0
        while top < H, rowDiff(b.sig, top, sig, top) <= same { top += 1 }
        if top == H { return false }   // 整帧没变
        var bot = 0
        while bot < H - top, rowDiff(b.sig, H - 1 - bot, sig, H - 1 - bot) <= same { bot += 1 }
        // 只有一小块在变（悬浮按钮淡入淡出、光标闪烁、动画）：不是滚动，跳过这一帧
        if top + bot >= H * 85 / 100 { return false }
        top = min(top, H * 4 / 10)
        bot = min(bot, H * 4 / 10)
        let bandStart = top, bandEnd = H - bot, band = bandEnd - bandStart
        guard band > 20 else { return false }

        // 2. 在中间区域找滚动量 s：新帧第 r 行 = 上一帧第 r+s 行（往下滚时 s > 0）
        let maxShift = band * 9 / 10
        let minOverlap = max(20, band / 10)
        var best = (s: 0, cost: Double.infinity)
        for s in -maxShift...maxShift where s != 0 {
            let r0 = max(bandStart, bandStart - s), r1 = min(bandEnd, bandEnd - s)
            guard r1 - r0 >= minOverlap else { continue }
            var total = 0, n = 0
            var r = r0
            while r < r1 {
                total += rowDiff(b.sig, r + s, sig, r)
                n += 1
                r += 3
                // 提前放弃：看过足够多行、已经明显比目前最好的差才放弃
                //（不能只看前几行：真实截图里常有一两行边线和下一帧对不上，会把正确答案误杀）
                if n >= 24, best.cost < .infinity, Double(total) > (best.cost * 1.5 + 2) * Double(cols) * Double(n) { break }
            }
            let cost = Double(total) / Double(max(n, 1) * cols)
            if cost < best.cost - 0.01 || (abs(cost - best.cost) < 0.01 && abs(s) < abs(best.s)) { best = (s, cost) }
        }

        // 精算：在粗搜结果 ±3 内用全部行再算一次（粗搜隔 3 行取样，可能差一两像素）
        if best.cost < .infinity {
            var fine = best
            fine.cost = .infinity
            for s2 in (best.s - 3)...(best.s + 3) where s2 != 0 && abs(s2) <= maxShift {
                let r0 = max(bandStart, bandStart - s2), r1 = min(bandEnd, bandEnd - s2)
                guard r1 - r0 >= minOverlap else { continue }
                var t = 0
                for r in r0..<r1 { t += rowDiff(b.sig, r + s2, sig, r) }
                let c = Double(t) / Double((r1 - r0) * cols)
                if c < fine.cost { fine = (s2, c) }
            }
            if fine.cost < .infinity { best = fine }
        }

        // 第一帧底部：现在知道底部固定栏有多高了，先把它从第一段里去掉（最后再接一次）
        if firstFrameTailOpen, pieces.count == 1 {
            pieces[0].to = bandEnd
            height = bandEnd
            baseEnd = bandEnd
            firstFrameTailOpen = false
        }

        if debugLog.count < 200 { debugLog.append("top \(top) bot \(bot) s \(best.s) cost \(String(format: "%.2f", best.cost))") }
        let matched = best.cost <= 10
        if matched && best.s < 0 { return false }      // 往回滚：忽略，仍以 base 为准
        if matched && best.s == 0 { return false }

        // 悬浮元素：只在中间区域下半部分找，找到就把拼接终点提到它上面
        if matched {
            let zone = bandStart + band * 55 / 100
            let s = best.s
            var hits: [Int] = []
            for r in zone..<bandEnd {
                let o = r * cols
                // 信号 1：对不上预测（新帧第 r 行应等于上一帧第 r+s 行）。能抓到正在淡入淡出的元素
                var residual = 0
                if r + s < bandEnd {
                    let ob = (r + s) * cols
                    for k in 0..<cols where abs(Int(sig[o + k]) - Int(b.sig[ob + k])) > 10 { residual += 1 }
                }
                // 信号 2：这一行内容在动，但有几个「不是背景色」的采样点原地没变
                var moved = 0, stillSalient = 0
                let sorted = sig[o..<(o + cols)].sorted()
                let bg = Int(sorted[cols / 2])
                for k in 0..<cols {
                    let now = Int(sig[o + k]), before = Int(b.sig[o + k])
                    if abs(now - before) > 8 { moved += 1 }
                    else if abs(now - before) <= 2 && abs(now - bg) > 12 { stillSalient += 1 }
                }
                if residual >= 2 || (moved >= 4 && stillSalient >= 2) { hits.append(r) }
            }
            for r in hits where r / 8 < floatVotes.count { floatVotes[r / 8] += 1 }
            if let firstCell = floatVotes.indices.first(where: { floatVotes[$0] >= 2 && $0 * 8 >= zone }) {
                let end = max(zone, firstCell * 8 - max(4, H / 100))
                if end < (floatEnd ?? Int.max) { floatEnd = end }
            }
        }
        let effectiveEnd = min(bandEnd, floatEnd ?? bandEnd)
        // 已经拼进去、但其实在悬浮元素下面的行：退回去（之后滚上来再拼干净的）
        if matched, baseEnd > effectiveEnd {
            retract(baseEnd - effectiveEnd)
            baseEnd = effectiveEnd
        }

        let newRows: Range<Int>
        if matched {
            // 上一帧已经接到第 baseEnd 行，对应新帧的第 baseEnd - s 行；从那里接到新帧中间区域（悬浮元素以上）的底部
            // （不能直接取「底部 s 行」：两帧判定的底部固定栏高度可能差几行，会重叠或漏行）
            let lower = max(bandStart, baseEnd - best.s)
            guard effectiveEnd > lower else { return false }
            newRows = lower..<effectiveEnd
        } else {
            // 对不上（滚太快 / 内容变了）：整段中间区域接上，记一次可能断开
            newRows = bandStart..<effectiveEnd
            gaps += 1
        }
        var take = newRows.count
        if height + take > Self.maxHeight { take = Self.maxHeight - height }
        guard take > 0 else { return false }
        // 只留需要的这几行（复制出来），不让整帧一直占内存
        if let slice = Self.copyRows(img, newRows.lowerBound, newRows.lowerBound + take) {
            pieces.append(Piece(img: slice, from: 0, to: take))
        }
        height += take
        base = (img, sig)
        baseEnd = newRows.lowerBound + take
        return true
    }

    /// 从已拼的末尾退回 k 行
    private func retract(_ k: Int) {
        var left = k
        while left > 0, let last = pieces.popLast() {
            let h = last.to - last.from
            if h > left {
                last.to -= left
                height -= left
                left = 0
                pieces.append(last)
            } else {
                height -= h
                left -= h
            }
        }
    }

    /// 合成整张长图：各段依次往下接，最后补上最后一帧底部（固定栏或还没接的部分）
    func compose() -> CGImage? {
        guard let b = base, frameWidth > 0 else { return nil }
        var parts = pieces
        if baseEnd < b.img.height, height < Self.maxHeight { parts.append(Piece(img: b.img, from: baseEnd, to: b.img.height)) }
        let total = parts.reduce(0) { $0 + ($1.to - $1.from) }
        guard total > 0, let ctx = CGContext(data: nil, width: frameWidth, height: total, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: b.img.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var y = 0   // 从上往下（CG 原点在左下，要换算）
        for p in parts {
            let h = p.to - p.from
            if let slice = p.image {
                ctx.draw(slice, in: CGRect(x: 0, y: total - y - h, width: frameWidth, height: h))
            }
            y += h
        }
        return ctx.makeImage()
    }

    /// 把一帧里 [from, to) 行复制成独立的小图
    static func copyRows(_ img: CGImage, _ from: Int, _ to: Int) -> CGImage? {
        let h = to - from
        guard h > 0, let part = img.cropping(to: CGRect(x: 0, y: from, width: img.width, height: h)),
              let ctx = CGContext(data: nil, width: img.width, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: img.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: img.width, height: h))
        return ctx.makeImage()
    }

    /// 每行 64 个灰度采样
    static func signature(_ img: CGImage) -> [UInt8] {
        let H = img.height
        var buf = [UInt8](repeating: 0, count: sigCols * H)
        buf.withUnsafeMutableBytes { p in
            guard let ctx = CGContext(data: p.baseAddress, width: sigCols, height: H, bitsPerComponent: 8, bytesPerRow: sigCols,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.interpolationQuality = .low
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: sigCols, height: H))
        }
        return buf   // 位图内存第 0 行是图片最上面一行
    }
}
