#if DEBUG
import AppKit
import SplittedCore

/// 只在 Debug 构建里有的测试入口，供 `scripts/drag-test.sh` 使用。命令行没有辅助功能权限，不能模拟鼠标，
/// 所以由 Splitted 自己发出合成的鼠标事件，走的是和真实拖动一样的路径（窗口服务器移动窗口、事件监听收到事件）。
///
/// 通知都是分布式通知，参数放在 userInfo 里，值都是字符串：
/// - `debug.drag`：`bundle` 应用最前面的窗口，按住标题栏拖进当前显示器上优先级为 `zone` 的分区；
///   有 `spanTo` 时接着按住 Option 拖到那个分区；`escape` 为 1 时松手前按一次 Esc；
///   `resize` 为 1 时改为抓住右下角拖，用来确认改大小不触发吸附。
/// - `debug.disableEventTap`：停用事件监听，模拟系统因超时停用它（PRD S4）；`invalidate` 为 1 时让监听对象失效。
/// - `debug.renderOverlay`：把主显示器的分区面板画成 PNG。
@MainActor
final class DebugCommands {
    static let prefix = "io.github.yinanzhaoxometry.splitted.debug."

    private let registry: WindowRegistry
    private let layouts: LayoutStore
    private let drag: DragCoordinator
    private var observers: [NSObjectProtocol] = []

    init(registry: WindowRegistry, layouts: LayoutStore, drag: DragCoordinator) {
        self.registry = registry
        self.layouts = layouts
        self.drag = drag
    }

    func start() {
        guard observers.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        observers.append(center.addObserver(forName: .init(Self.prefix + "drag"), object: nil, queue: .main) { [weak self] note in
            let info = (note.userInfo as? [String: String]) ?? [:]
            MainActor.assumeIsolated { self?.simulateDrag(info) }
        })
        observers.append(center.addObserver(forName: .init(Self.prefix + "disableEventTap"), object: nil, queue: .main) { [weak self] note in
            let invalidate = (note.userInfo as? [String: String])?["invalidate"] == "1"
            MainActor.assumeIsolated { self?.drag.debugDisableEventTap(invalidate: invalidate) }
        })
        observers.append(center.addObserver(forName: .init(Self.prefix + "renderOverlay"), object: nil, queue: .main) { [weak self] note in
            let info = (note.userInfo as? [String: String]) ?? [:]
            MainActor.assumeIsolated { self?.renderOverlay(info) }
        })
    }

    func stop() {
        for observer in observers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        observers.removeAll()
    }

    /// `debug.renderOverlay`：把主显示器的分区面板画到 `path`，高亮 `zone`，有 `spanTo` 时画跨区。
    private func renderOverlay(_ info: [String: String]) {
        guard let geometry = DisplayCatalog.current().first,
              let zones = layouts.layouts.layout(forDisplayKey: geometry.key)?.zones,
              let path = info["path"] else { return }
        let display = DragDisplay(geometry: geometry, zones: zones)
        var target: DragTarget?
        if let anchor = zones.first(where: { String($0.priority) == info["zone"] }) {
            let end = zones.first { String($0.priority) == info["spanTo"] }
            let span = ZoneEngine.span(from: anchor, to: end ?? anchor, zones: zones, visibleFrame: geometry.visibleFrame)
            target = DragTarget(
                displayKey: geometry.key, visibleFrame: geometry.visibleFrame,
                zones: end == nil ? [anchor] : span.zones,
                frame: end == nil ? ZoneEngine.frame(of: anchor.rect, in: geometry.visibleFrame) : span.frame,
                isSpan: end != nil
            )
        }
        let data = ZoneOverlay.debugRender(display: display, target: target, scale: 0.5)
        try? data?.write(to: URL(fileURLWithPath: path))
    }

    private func simulateDrag(_ info: [String: String]) {
        func fail(_ reason: String) {
            Diagnostics.record("debug.drag", level: .warning, ["bundle": info["bundle"], "error": reason])
        }
        guard let bundle = info["bundle"], let zonePriority = info["zone"].flatMap(Int.init) else {
            return fail("needs bundle and zone")
        }
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundle).map(\.processIdentifier))
        guard let entry = WindowList.onScreen().first(where: {
            pids.contains($0.pid) && $0.layer == 0 && registry[$0.windowID]?.isManageable == true
        }) else { return fail("no window") }
        guard let display = ZoneEngine.display(for: entry.frame, among: DisplayCatalog.current()),
              let zones = layouts.layouts.layout(forDisplayKey: display.key)?.zones else { return fail("no layout") }
        func center(of priority: Int) -> CGPoint? {
            zones.first { $0.priority == priority }.map {
                let frame = ZoneEngine.frame(of: $0.rect, in: display.visibleFrame)
                return CGPoint(x: frame.midX, y: frame.midY)
            }
        }
        guard let first = center(of: zonePriority) else { return fail("no zone \(zonePriority)") }
        let spanTo = info["spanTo"].flatMap(Int.init)
        let second = spanTo.flatMap(center(of:))
        if spanTo != nil, second == nil { return fail("no zone \(spanTo!)") }
        // 标题栏，避开左上角的三个按钮；`resize` 为 1 时抓右下角改大小。
        // `grab` 为“x,y”时按相对窗口左上角的偏移抓。
        let resize = info["resize"] == "1"
        let offset = info["grab"].map { $0.split(separator: ",").compactMap { Double($0) } }
        let grab = if resize {
            CGPoint(x: entry.frame.maxX - 2, y: entry.frame.maxY - 2)
        } else if let offset, offset.count == 2 {
            CGPoint(x: entry.frame.minX + offset[0], y: entry.frame.minY + offset[1])
        } else {
            CGPoint(x: entry.frame.minX + min(120, entry.frame.width / 2), y: entry.frame.minY + 10)
        }
        // 抓的位置被别的窗口挡住时不发事件，免得拖到用户正在用的窗口。
        let onTop = DragTargeting.windowUnder(grab, in: WindowList.onScreen(), excludingPID: ProcessInfo.processInfo.processIdentifier)
        guard onTop?.windowID == entry.windowID else { return fail("covered by window \(onTop?.windowID ?? 0)") }
        Diagnostics.record("debug.drag", [
            "bundle": bundle, "window": entry.windowID, "zone": zonePriority, "spanTo": spanTo,
            "escape": info["escape"] == "1" ? true : nil, "resize": resize ? true : nil,
        ])
        let script = DragScript(grab: grab, first: first, second: second, escape: info["escape"] == "1")
        Task.detached { script.run() }
    }
}

/// 在后台线程上发出一次拖动的合成事件。主线程要处理事件监听转来的事件，不能在这里睡眠。
private struct DragScript: Sendable {
    let grab: CGPoint
    let first: CGPoint
    let second: CGPoint?
    let escape: Bool

    func run() {
        let source = CGEventSource(stateID: .hidSystemState)
        let saved = CGEvent(source: nil)?.location
        mouse(.mouseMoved, at: grab, source: source)
        pause(50)
        mouse(.leftMouseDown, at: grab, source: source)
        pause(80)
        // 先挪一点：标题栏可能正好就在目标分区中央，直接拖过去窗口不动。
        let nudge = CGPoint(x: grab.x + 40, y: grab.y + 40)
        move(from: grab, to: nudge, flags: [], source: source)
        move(from: nudge, to: first, flags: [], source: source)
        pause(150)
        var last = first
        var flags: CGEventFlags = []
        if let second {
            flags = .maskAlternate
            mouse(.leftMouseDragged, at: first, flags: flags, source: source)
            pause(100)
            move(from: first, to: second, flags: flags, source: source)
            pause(150)
            last = second
        }
        if escape {
            for down in [true, false] {
                CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap)
                pause(30)
            }
            pause(50)
        }
        mouse(.leftMouseUp, at: last, flags: flags, source: source)
        pause(50)
        if let saved { CGWarpMouseCursorPosition(saved) }
    }

    private func move(from start: CGPoint, to end: CGPoint, flags: CGEventFlags, source: CGEventSource?) {
        let steps = 30
        var previous = start
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            mouse(.leftMouseDragged, at: point, delta: CGPoint(x: point.x - previous.x, y: point.y - previous.y), flags: flags, source: source)
            previous = point
            pause(10)
        }
    }

    private func mouse(
        _ type: CGEventType,
        at point: CGPoint,
        delta: CGPoint = .zero,
        flags: CGEventFlags = [],
        source: CGEventSource?
    ) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
        event.flags = flags
        // 应用自己处理拖动的窗口（标题栏和内容区连在一起的那种）按事件里的位移移动窗口。
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(delta.x.rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(delta.y.rounded()))
        if type == .leftMouseDown || type == .leftMouseUp {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        event.post(tap: .cghidEventTap)
    }

    private func pause(_ milliseconds: UInt32) {
        usleep(milliseconds * 1000)
    }
}
#endif
