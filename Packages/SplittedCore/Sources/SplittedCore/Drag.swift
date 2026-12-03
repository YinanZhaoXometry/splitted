import CoreGraphics
import Foundation

/// 拖动时一台有布局的显示器和它的分区。
public struct DragDisplay: Equatable, Sendable {
    public var geometry: DisplayGeometry
    public var zones: [Zone]

    public init(geometry: DisplayGeometry, zones: [Zone]) {
        self.geometry = geometry
        self.zones = zones
    }
}

/// 拖动时高亮的分区，也是松手后的目标区域（PRD 4.2、4.3）。
public struct DragTarget: Equatable, Sendable {
    public var displayKey: String
    public var visibleFrame: CGRect
    /// 高亮的分区，按优先级排列。跨区时是和目标区域有重叠的所有分区。
    public var zones: [Zone]
    /// 全局坐标。
    public var frame: CGRect
    /// 按住 Option 跨区。
    public var isSpan: Bool

    public init(displayKey: String, visibleFrame: CGRect, zones: [Zone], frame: CGRect, isSpan: Bool) {
        self.displayKey = displayKey
        self.visibleFrame = visibleFrame
        self.zones = zones
        self.frame = frame
        self.isSpan = isSpan
    }
}

/// 一次拖动的状态机（架构 6.2）。
///
/// 按下鼠标时调用方从系统窗口列表找出光标下的窗口，之后把这个窗口的边框采样和鼠标事件依次交给它。
/// 原点变了而尺寸没变才算移动窗口，这时才显示分区面板；松手时有高亮就吸附。
public struct DragSession: Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        /// 按下了一个窗口，还不知道是移动、改大小还是普通点击。
        case pressed
        case moving
        /// 移动中按住了 Option。
        case spanning
    }

    public enum Ending: Equatable, Sendable {
        /// 松手时有高亮的分区。
        case snap(DragTarget)
        /// 松手时光标不在任何分区里，窗口停在原处。
        case dropped
        /// 按了 Esc，或者被调用方取消。
        case cancelled
        /// 按下后窗口尺寸变了：在改大小，不是移动。
        case resized
        /// 窗口没动就松手了：普通点击。
        case released
    }

    public enum Effect: Equatable, Sendable {
        case none
        /// 开始移动窗口：显示分区面板，开始拦截 Esc。
        case began
        /// 高亮变了。
        case targetChanged
        /// 这次拖动结束。显示过分区面板的要收起。
        case ended(Ending)
    }

    private struct Hit {
        var display: DragDisplay
        var zone: Zone
    }

    public private(set) var phase = Phase.idle
    public private(set) var windowID: CGWindowID?
    public private(set) var target: DragTarget?
    /// 按下时有布局的显示器。
    public private(set) var displays: [DragDisplay] = []
    private var pressedFrame = CGRect.null
    private var pointer = CGPoint.zero
    private var isOptionDown = false
    /// 跨区的起点。按下 Option 时光标不在任何分区里，就是之后第一个进入的分区。
    private var anchor: Hit?

    public init() {}

    /// 正在移动窗口：分区面板显示着，Esc 要拦截。
    public var isActive: Bool { phase == .moving || phase == .spanning }

    /// 按下了一个窗口。之前的拖动没正常结束（例如漏了松开事件）时直接丢弃，调用方应先 `cancel()`。
    public mutating func press(
        windowID: CGWindowID,
        frame: CGRect,
        at point: CGPoint,
        optionDown: Bool,
        displays: [DragDisplay]
    ) -> Effect {
        self = DragSession()
        phase = .pressed
        self.windowID = windowID
        self.displays = displays
        pressedFrame = frame
        pointer = point
        isOptionDown = optionDown
        return .none
    }

    /// 从窗口列表读到的被按下窗口的边框。只在还没判定移动时起作用。
    public mutating func windowFrameChanged(_ frame: CGRect) -> Effect {
        guard phase == .pressed else { return .none }
        if !Self.isSame(frame.size, pressedFrame.size) {
            return end(.resized)
        }
        guard !Self.isSame(frame.origin, pressedFrame.origin) else { return .none }
        phase = .moving
        retarget()
        return .began
    }

    /// 拖动事件。修饰键标志也从这里读：安全输入时收不到修饰键变化事件。
    public mutating func pointerMoved(to point: CGPoint, optionDown: Bool) -> Effect {
        pointer = point
        isOptionDown = optionDown
        guard isActive else { return .none }
        return retarget() ? .targetChanged : .none
    }

    public mutating func optionChanged(_ down: Bool) -> Effect {
        pointerMoved(to: pointer, optionDown: down)
    }

    /// 只在移动中拦截 Esc（架构 6.2 第 4 点），返回 `.none` 时调用方不要拦截这个按键。
    public mutating func escape() -> Effect {
        isActive ? end(.cancelled) : .none
    }

    public mutating func release(at point: CGPoint, optionDown: Bool) -> Effect {
        switch phase {
        case .idle:
            return .none
        case .pressed:
            return end(.released)
        case .moving, .spanning:
            _ = pointerMoved(to: point, optionDown: optionDown)
            return end(target.map(Ending.snap) ?? .dropped)
        }
    }

    /// 暂停、窗口消失、漏了松开事件等情况下结束这次拖动。
    public mutating func cancel() -> Effect {
        phase == .idle ? .none : end(.cancelled)
    }

    // MARK: -

    private mutating func end(_ ending: Ending) -> Effect {
        self = DragSession()
        return .ended(ending)
    }

    /// 按光标位置和 Option 状态重新计算高亮，返回高亮是否变了。
    @discardableResult
    private mutating func retarget() -> Bool {
        let hit = hit(at: pointer)
        let previous = target
        if isOptionDown {
            if phase == .moving {
                phase = .spanning
                anchor = hit
            }
            // 光标到了另一台显示器上，跨区从那台显示器重新开始。
            if let hit, anchor?.display.geometry.key != hit.display.geometry.key {
                anchor = hit
            }
            if let hit, let anchor {
                let span = ZoneEngine.span(
                    from: anchor.zone, to: hit.zone, zones: hit.display.zones, visibleFrame: hit.display.geometry.visibleFrame
                )
                target = DragTarget(
                    displayKey: hit.display.geometry.key, visibleFrame: hit.display.geometry.visibleFrame,
                    zones: span.zones, frame: span.frame, isSpan: true
                )
            } else {
                target = nil
            }
        } else {
            phase = .moving
            anchor = nil
            target = hit.map { hit in
                DragTarget(
                    displayKey: hit.display.geometry.key, visibleFrame: hit.display.geometry.visibleFrame,
                    zones: [hit.zone], frame: ZoneEngine.frame(of: hit.zone.rect, in: hit.display.geometry.visibleFrame),
                    isSpan: false
                )
            }
        }
        return target != previous
    }

    private func hit(at point: CGPoint) -> Hit? {
        guard let geometry = ZoneEngine.display(containing: point, among: displays.map(\.geometry)),
              let display = displays.first(where: { $0.geometry.key == geometry.key }),
              let zone = ZoneEngine.hitTest(point, zones: display.zones, visibleFrame: geometry.visibleFrame) else {
            return nil
        }
        return Hit(display: display, zone: zone)
    }

    /// 窗口列表的边框是整点，差半个点以内算没变。
    private static func isSame(_ a: CGSize, _ b: CGSize) -> Bool {
        abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }

    private static func isSame(_ a: CGPoint, _ b: CGPoint) -> Bool {
        abs(a.x - b.x) < 0.5 && abs(a.y - b.y) < 0.5
    }
}

/// 按下鼠标时找出要拖的窗口（架构 6.2 第 1 点）。只看系统窗口列表，不向目标应用发辅助功能请求，
/// 所以刚启动、还没就绪的应用也不会让这一步失败。
public enum DragTargeting {
    /// 光标下最上层的普通窗口。entries 是当前桌面上的窗口，按窗口列表的顺序从前到后。
    /// 层级不为 0 的窗口（菜单、浮动面板、程序坞、Splitted 的分区面板）不会被拖动吸附，直接跳过；
    /// 完全透明的窗口和 Splitted 自己的窗口也跳过。
    public static func windowUnder(
        _ point: CGPoint,
        in entries: [WindowListEntry],
        excludingPID: pid_t
    ) -> WindowListEntry? {
        entries.first {
            $0.isOnScreen && $0.layer == 0 && $0.alpha > 0 && $0.pid != excludingPID && $0.frame.contains(point)
        }
    }
}
