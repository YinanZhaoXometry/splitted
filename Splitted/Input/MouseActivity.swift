import AppKit

/// 记录最近的鼠标按下位置，用来判断用户有没有动某个窗口（PRD 4.4“不打扰用户”）。
/// M4 有了 `EventTap` 之后改用它的事件。
@MainActor
final class MouseActivity {
    private struct Press {
        let time: ContinuousClock.Instant
        /// 全局坐标。
        let point: CGPoint
    }

    /// 校验期最长约 2 秒，更早的按下记录用不到。
    private static let retention: Duration = .seconds(5)

    private var monitor: Any?
    private var presses: [Press] = []

    var isButtonDown: Bool { NSEvent.pressedMouseButtons & 1 != 0 }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            // 全局监听的回调在主线程上。CGEvent 的坐标就是全局坐标。
            guard let point = event.cgEvent?.location else { return }
            MainActor.assumeIsolated { self?.record(point) }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        presses.removeAll()
    }

    /// since 之后有没有在这些区域里按下过鼠标。
    func pressed(inAnyOf frames: [CGRect], since: ContinuousClock.Instant) -> Bool {
        presses.contains { press in
            press.time >= since && frames.contains { $0.contains(press.point) }
        }
    }

    private func record(_ point: CGPoint) {
        let now = ContinuousClock.now
        presses.removeAll { now - $0.time > Self.retention }
        presses.append(Press(time: now, point: point))
    }
}
