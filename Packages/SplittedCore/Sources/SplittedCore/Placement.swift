import CoreGraphics
import Foundation

/// 自动归位不处理一个新窗口的原因，写进诊断日志（PRD 4.4）。
public enum AutoPlaceSkip: String, Sendable {
    /// 暂停中，或者自动归位已关闭。
    case disabled
    case notStandard
    case fullScreen
    case minimized
    case appHidden
    case noFrame
    /// 窗口中心点不在任何显示器上。
    case offScreen
    /// 窗口所在的显示器没有布局，或者布局里没有分区。
    case noLayout
    /// 吸附完成前用户已经开始拖动这个窗口。
    case userMoving
}

/// 判断一个新窗口要不要自动归位时用到的状态。
public struct PlacementCandidate: Sendable {
    public var isStandard: Bool
    public var isFullScreen: Bool
    public var isMinimized: Bool
    public var isAppHidden: Bool
    /// 全局坐标。
    public var frame: CGRect?

    public init(isStandard: Bool, isFullScreen: Bool, isMinimized: Bool, isAppHidden: Bool, frame: CGRect?) {
        self.isStandard = isStandard
        self.isFullScreen = isFullScreen
        self.isMinimized = isMinimized
        self.isAppHidden = isAppHidden
        self.frame = frame
    }
}

/// 新窗口要去的分区。
public struct PlacementTarget: Equatable, Sendable {
    public var displayKey: String
    public var visibleFrame: CGRect
    public var zone: Zone
    /// 分区的全局坐标。
    public var frame: CGRect
    /// 所有分区都被占用，叠放到优先级 1 的分区。
    public var isStacked: Bool

    public init(displayKey: String, visibleFrame: CGRect, zone: Zone, frame: CGRect, isStacked: Bool) {
        self.displayKey = displayKey
        self.visibleFrame = visibleFrame
        self.zone = zone
        self.frame = frame
        self.isStacked = isStacked
    }
}

public enum PlacementDecision: Equatable, Sendable {
    case place(PlacementTarget)
    case skip(AutoPlaceSkip)
}

/// Splitted 启动时识别出的、已经吸附好的窗口。
public struct AdoptedSnap: Equatable, Sendable {
    public var displayKey: String
    public var span: ZoneSpan
}

/// PRD 4.4 和 4.5 里“新窗口去哪里、已有窗口算不算占用”的判断。
public enum AutoPlacement {
    /// 新窗口的去处：窗口中心点所在显示器的布局里，优先级最高的空闲分区；全满则叠放到优先级 1。
    /// snappedWindows 只包括当前桌面上可见的吸附窗口；分区编号全局唯一，所以可以包括所有显示器上的窗口。
    public static func decide(
        _ candidate: PlacementCandidate,
        displays: [DisplayGeometry],
        layouts: LayoutsFile,
        snappedWindows: [SnappedWindow]
    ) -> PlacementDecision {
        guard candidate.isStandard else { return .skip(.notStandard) }
        guard !candidate.isFullScreen else { return .skip(.fullScreen) }
        guard !candidate.isMinimized else { return .skip(.minimized) }
        guard !candidate.isAppHidden else { return .skip(.appHidden) }
        guard let frame = candidate.frame else { return .skip(.noFrame) }
        guard let display = ZoneEngine.display(for: frame, among: displays) else { return .skip(.offScreen) }
        guard let zones = layouts.layout(forDisplayKey: display.key)?.zones, !zones.isEmpty else {
            return .skip(.noLayout)
        }
        let occupied = ZoneEngine.occupiedZones(zones: zones, snappedWindows: snappedWindows)
        guard let zone = ZoneEngine.zoneForNewWindow(zones: zones, occupied: occupied) else { return .skip(.noLayout) }
        return .place(PlacementTarget(
            displayKey: display.key,
            visibleFrame: display.visibleFrame,
            zone: zone,
            frame: ZoneEngine.frame(of: zone.rect, in: display.visibleFrame),
            isStacked: occupied.contains(zone.id)
        ))
    }

    /// Splitted 启动时已经在屏幕上的窗口：边框与所在显示器上某个分区或跨区的目标区域对得上，就登记为占用。
    public static func adoption(
        of windowFrame: CGRect,
        displays: [DisplayGeometry],
        layouts: LayoutsFile
    ) -> AdoptedSnap? {
        guard let display = ZoneEngine.display(for: windowFrame, among: displays),
              let zones = layouts.layout(forDisplayKey: display.key)?.zones,
              let span = ZoneEngine.snapMatching(windowFrame, zones: zones, visibleFrame: display.visibleFrame) else {
            return nil
        }
        return AdoptedSnap(displayKey: display.key, span: span)
    }

    /// 保存布局、Dock 或分辨率变化后，一条吸附记录是否仍然成立（架构 4.3）：
    /// 它占用的分区都还在这台显示器的布局里，并且这些分区的外接矩形和吸附时一样。
    public static func isSnapStillValid(
        zoneIDs: Set<Zone.ID>,
        zoneFrame: CGRect,
        displayKey: String,
        displays: [DisplayGeometry],
        layouts: LayoutsFile,
        tolerance: CGFloat = ZoneEngine.defaultTolerance
    ) -> Bool {
        guard let display = displays.first(where: { $0.key == displayKey }),
              let zones = layouts.layout(forDisplayKey: displayKey)?.zones else { return false }
        let frames = zones.filter { zoneIDs.contains($0.id) }.map { ZoneEngine.frame(of: $0.rect, in: display.visibleFrame) }
        guard !frames.isEmpty, frames.count == zoneIDs.count else { return false }
        let union = frames.dropFirst().reduce(frames[0]) { $0.union($1) }
        return union.isApproximatelyEqual(to: zoneFrame, tolerance: tolerance)
    }
}

/// 设置完位置和大小后，窗口应停的边框（PRD 4.2 特殊窗口、架构 4.3）。
public enum WindowFit {
    /// - Parameter appliedSize: 能调整大小的窗口传设置后回读到的尺寸；不能调整大小的传窗口原来的尺寸。
    public static func expectedFrame(
        target: CGRect,
        appliedSize: CGSize,
        isResizable: Bool,
        visibleFrame: CGRect,
        tolerance: CGFloat = ZoneEngine.defaultTolerance
    ) -> CGRect {
        if isResizable,
           abs(appliedSize.width - target.width) <= tolerance,
           abs(appliedSize.height - target.height) <= tolerance {
            return target
        }
        return ZoneEngine.fittedFrame(
            windowSize: appliedSize, isResizable: isResizable, target: target, visibleFrame: visibleFrame
        )
    }
}

/// 吸附后的校验期（架构 7.2）：从第一次设置算起，在 50、150、400、800、1500 毫秒各回读一次。
/// 被应用改回去就重新设置，最多 3 次；用户动了这个窗口就停止，不和用户抢。
/// 最后一个回读点上刚重新设置过时，再等 150 毫秒确认一次。
public struct SnapVerifier: Sendable {
    public static let checkpoints: [Duration] = [
        .milliseconds(50), .milliseconds(150), .milliseconds(400), .milliseconds(800), .milliseconds(1500),
    ]
    public static let maxReapplies = 3
    public static let settleDelay: Duration = .milliseconds(150)

    public enum Outcome: String, Sendable {
        case verified
        /// 重新设置 3 次后仍不一致，接受实际结果。
        case gaveUp
        case userMoved
        case windowGone
        /// 最后一次回读失败（例如应用超时），不知道结果。
        case unreadable
    }

    public enum Action: Equatable, Sendable {
        /// 再过这么久回读一次。
        case wait(Duration)
        /// 重新设置，然后调用 `reapplied(expected:elapsed:)`。
        case reapply
        case finished(Outcome)
    }

    public private(set) var expected: CGRect
    public private(set) var reapplies = 0
    private let tolerance: CGFloat

    public init(expected: CGRect, tolerance: CGFloat = ZoneEngine.defaultTolerance) {
        self.expected = expected
        self.tolerance = tolerance
    }

    public static var firstDelay: Duration { checkpoints[0] }

    /// elapsed 是从第一次设置到这次回读的时间。actual 为 nil 表示窗口已经不在了。
    /// userInteracted：从上次设置以来用户在这个窗口上按下过鼠标。
    public mutating func check(actual: CGRect?, elapsed: Duration, userInteracted: Bool) -> Action {
        guard let actual else { return .finished(.windowGone) }
        if actual.isApproximatelyEqual(to: expected, tolerance: tolerance) {
            return nextCheckpoint(after: elapsed).map(Action.wait) ?? .finished(.verified)
        }
        if userInteracted { return .finished(.userMoved) }
        return reapplies < Self.maxReapplies ? .reapply : .finished(.gaveUp)
    }

    /// 这次没读到边框（例如应用超时）：跳过，等下一个回读点；没有回读点了就以 `unreadable` 结束。
    public func skipped(elapsed: Duration) -> Action {
        nextCheckpoint(after: elapsed).map(Action.wait) ?? .finished(.unreadable)
    }

    public mutating func reapplied(expected: CGRect, elapsed: Duration) -> Action {
        reapplies += 1
        self.expected = expected
        return .wait(nextCheckpoint(after: elapsed) ?? Self.settleDelay)
    }

    private func nextCheckpoint(after elapsed: Duration) -> Duration? {
        Self.checkpoints.first { $0 > elapsed }.map { $0 - elapsed }
    }
}
