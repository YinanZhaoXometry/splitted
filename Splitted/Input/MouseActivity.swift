import AppKit

/// 记录最近的鼠标按下位置，用来判断用户有没有动某个窗口（PRD 4.4“不打扰用户”）。
/// 按下事件来自 `EventTap`，由 `DragCoordinator` 转进来。
@MainActor
final class MouseActivity {
    private struct Press {
        let time: ContinuousClock.Instant
        /// 全局坐标。
        let point: CGPoint
    }

    /// 校验期最长约 2 秒，更早的按下记录用不到。
    private static let retention: Duration = .seconds(5)

    private var presses: [Press] = []

    var isButtonDown: Bool { NSEvent.pressedMouseButtons & 1 != 0 }

    func reset() {
        presses.removeAll()
    }

    /// since 之后有没有在这些区域里按下过鼠标。
    func pressed(inAnyOf frames: [CGRect], since: ContinuousClock.Instant) -> Bool {
        presses.contains { press in
            press.time >= since && frames.contains { $0.contains(press.point) }
        }
    }

    func record(_ point: CGPoint, at time: ContinuousClock.Instant) {
        presses.removeAll { time - $0.time > Self.retention }
        presses.append(Press(time: time, point: point))
    }
}
