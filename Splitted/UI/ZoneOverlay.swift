import AppKit
import SplittedCore

/// 拖动时的分区面板（PRD 4.2 第 1 到 3 点）：每台有布局的显示器一个透明面板，盖住可用区域，
/// 画出所有分区和优先级数字，高亮光标所在的分区；跨区时一起高亮，并画出目标区域的轮廓。
/// 面板不接收鼠标事件，也不会让 Splitted 变成活跃应用。
@MainActor
final class ZoneOverlay {
    private var panels: [String: OverlayPanel] = [:]
    private var visibleKeys: Set<String> = []

    func show(displays: [DragDisplay], target: DragTarget?) {
        let keys = Set(displays.map(\.geometry.key))
        for key in visibleKeys.subtracting(keys) {
            panels[key]?.orderOut(nil)
        }
        for display in displays {
            let key = display.geometry.key
            let panel = panels[key] ?? OverlayPanel()
            panels[key] = panel
            panel.setFrame(DisplayCatalog.appKitFrame(fromGlobal: display.geometry.visibleFrame), display: false)
            panel.zoneView.configure(display: display, target: target?.displayKey == key ? target : nil)
            panel.orderFrontRegardless()
        }
        visibleKeys = keys
    }

    func update(target: DragTarget?) {
        for key in visibleKeys {
            panels[key]?.zoneView.target = target?.displayKey == key ? target : nil
        }
    }

    func hide() {
        for key in visibleKeys {
            panels[key]?.orderOut(nil)
        }
        visibleKeys = []
    }

    #if DEBUG
    /// 把一台显示器的分区面板画成 PNG，垫一层灰色当作桌面。命令行没有屏幕录制权限，只能这样看效果。
    static func debugRender(display: DragDisplay, target: DragTarget?, scale: CGFloat) -> Data? {
        let size = display.geometry.visibleFrame.size
        let view = ZoneOverlayView(frame: CGRect(origin: .zero, size: size))
        view.configure(display: display, target: target)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor(white: 0.55, alpha: 1).setFill()
        CGRect(origin: .zero, size: size).fill()
        view.displayIgnoringOpacity(view.bounds, in: NSGraphicsContext.current!)
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
    #endif
}

private final class OverlayPanel: NSPanel {
    let zoneView = ZoneOverlayView()

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        contentView = zoneView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 坐标系左上角原点，和全局坐标同向，原点是显示器可用区域的左上角。
private final class ZoneOverlayView: NSView {
    private static let inset: CGFloat = 4
    private static let cornerRadius: CGFloat = 10

    private var origin = CGPoint.zero
    /// 面积大的先画，重叠时小分区在上面。
    private var zones: [(zone: Zone, frame: CGRect)] = []
    var target: DragTarget? {
        didSet { if target != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    func configure(display: DragDisplay, target: DragTarget?) {
        let visibleFrame = display.geometry.visibleFrame
        origin = visibleFrame.origin
        zones = display.zones
            .map { (zone: $0, frame: ZoneEngine.frame(of: $0.rect, in: visibleFrame)) }
            .sorted { $0.frame.width * $0.frame.height > $1.frame.width * $1.frame.height }
        self.target = target
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let opacity = SettingsFile.defaultValue.overlayOpacity
        let accent = NSColor.controlAccentColor
        let highlighted = Set(target?.zones.map(\.id) ?? [])

        for (zone, frame) in zones {
            let isHighlighted = highlighted.contains(zone.id)
            let rect = local(frame).insetBy(dx: Self.inset, dy: Self.inset)
            let path = NSBezierPath(roundedRect: rect, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
            (isHighlighted ? accent.withAlphaComponent(min(1, opacity * 1.6)) : NSColor.black.withAlphaComponent(opacity * 0.5)).setFill()
            path.fill()
            (isHighlighted ? accent : NSColor.white.withAlphaComponent(0.7)).setStroke()
            path.lineWidth = isHighlighted ? 4 : 2
            path.stroke()
            drawPriority(zone.priority, in: rect)
        }

        if let target, target.isSpan {
            let rect = local(target.frame).insetBy(dx: Self.inset / 2, dy: Self.inset / 2)
            let outline = NSBezierPath(roundedRect: rect, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
            outline.lineWidth = 3
            outline.setLineDash([14, 8], count: 2, phase: 0)
            NSColor.white.setStroke()
            outline.stroke()
        }
    }

    private func local(_ frame: CGRect) -> CGRect {
        frame.offsetBy(dx: -origin.x, dy: -origin.y)
    }

    private func drawPriority(_ priority: Int, in rect: CGRect) {
        let size = min(max(min(rect.width, rect.height) * 0.18, 28), 96)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
        shadow.shadowBlurRadius = 6
        let text = NSAttributedString(string: String(priority), attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .semibold),
            .foregroundColor: NSColor.white,
            .shadow: shadow,
        ])
        let textSize = text.size()
        text.draw(at: CGPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2))
    }
}
