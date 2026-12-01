import AppKit

/// 贴图：把截图钉在所有窗口最上层，可拖动；双击或 Esc 关闭，滚轮缩放
final class PinWindow: NSPanel {
    private static var open: [PinWindow] = []
    private let image: NSImage

    static func pin(url: URL) {
        guard let image = NSImage(contentsOf: url) else { return }
        let w = PinWindow(image: image)
        open.append(w)
        w.makeKeyAndOrderFront(nil)
    }

    init(image: NSImage) {
        self.image = image
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        let s = min(1, vf.width * 0.6 / image.size.width, vf.height * 0.6 / image.size.height)
        let size = NSSize(width: image.size.width * s, height: image.size.height * s)
        let rect = NSRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        level = .floating
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentAspectRatio = image.size
        let iv = PinImageView()
        iv.image = image
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.wantsLayer = true
        iv.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.6).cgColor
        iv.layer?.borderWidth = 1
        contentView = iv
    }

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { closePin() } // Esc
        else if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([image])
        } else { super.keyDown(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        let factor = 1 + event.scrollingDeltaY * 0.01
        var f = frame
        let newW = max(60, min(f.width * factor, image.size.width * 3))
        let newH = newW * image.size.height / image.size.width
        f.origin.x += (f.width - newW) / 2
        f.origin.y += (f.height - newH) / 2
        f.size = NSSize(width: newW, height: newH)
        setFrame(f, display: true)
    }

    func closePin() {
        orderOut(nil)
        PinWindow.open.removeAll { $0 === self }
    }
}

private final class PinImageView: NSImageView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { (window as? PinWindow)?.closePin() }
        else { window?.performDrag(with: event) }
    }
}
