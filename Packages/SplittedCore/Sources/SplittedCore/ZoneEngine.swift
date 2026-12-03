import CoreGraphics
import Foundation

/// 一次跨区的结果：目标区域，以及和它有重叠的分区（按优先级排列）。
public struct ZoneSpan: Equatable, Sendable {
    public var frame: CGRect
    public var zones: [Zone]

    public init(frame: CGRect, zones: [Zone]) {
        self.frame = frame
        self.zones = zones
    }
}

/// 一个由 Splitted 吸附过、当前可见的窗口。
public struct SnappedWindow: Equatable, Sendable {
    public var zoneIDs: Set<Zone.ID>
    /// 吸附完成时认可的边框。应用限制了窗口尺寸时，它就是 `ZoneEngine.fittedFrame` 的结果，不一定等于分区边框。
    public var targetFrame: CGRect
    public var actualFrame: CGRect

    public init(zoneIDs: Set<Zone.ID>, targetFrame: CGRect, actualFrame: CGRect) {
        self.zoneIDs = zoneIDs
        self.targetFrame = targetFrame
        self.actualFrame = actualFrame
    }
}

/// “窗口应该去哪里”的全部判断，对应 PRD 4.2 到 4.5 的分区规则。
/// 所有 `CGRect` 和 `CGPoint` 都是全局坐标：左上角原点，以主显示器为基准。
public enum ZoneEngine {
    /// 判断占用、识别已吸附窗口时允许的误差。
    public static let defaultTolerance: CGFloat = 2

    /// 比例坐标换算成全局坐标。四条边各自取整到整点，相邻分区共用的边换算后仍然重合。
    public static func frame(of rect: NormalizedRect, in visibleFrame: CGRect) -> CGRect {
        let minX = (visibleFrame.minX + rect.x * visibleFrame.width).rounded()
        let maxX = (visibleFrame.minX + (rect.x + rect.width) * visibleFrame.width).rounded()
        let minY = (visibleFrame.minY + rect.y * visibleFrame.height).rounded()
        let maxY = (visibleFrame.minY + (rect.y + rect.height) * visibleFrame.height).rounded()
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 光标命中的分区：面积最小者优先，面积相同取优先级高的。
    public static func hitTest(_ point: CGPoint, zones: [Zone], visibleFrame: CGRect) -> Zone? {
        zones
            .map { (zone: $0, frame: frame(of: $0.rect, in: visibleFrame)) }
            .filter { $0.frame.containsIncludingEdges(point) }
            .min { a, b in
                if a.frame.area != b.frame.area { return a.frame.area < b.frame.area }
                return a.zone.priority < b.zone.priority
            }?
            .zone
    }

    /// Option 跨区：起点和终点分区的外接矩形，以及与它有重叠的所有分区。
    public static func span(from anchor: Zone, to current: Zone, zones: [Zone], visibleFrame: CGRect) -> ZoneSpan {
        let target = frame(of: anchor.rect, in: visibleFrame).union(frame(of: current.rect, in: visibleFrame))
        let covered = zones
            .filter { frame(of: $0.rect, in: visibleFrame).overlapsWithArea(target) }
            .sorted { $0.priority < $1.priority }
        return ZoneSpan(frame: target, zones: covered)
    }

    /// 当前被占用的分区。调用方只传入可见的窗口（没有最小化、隐藏或全屏）。
    /// 窗口偏离吸附时的边框超过 tolerance 就不再占用；它记录的分区已不在布局里的部分忽略。
    public static func occupiedZones(
        zones: [Zone],
        snappedWindows: [SnappedWindow],
        tolerance: CGFloat = defaultTolerance
    ) -> Set<Zone.ID> {
        let layoutZoneIDs = Set(zones.map(\.id))
        var occupied = Set<Zone.ID>()
        for window in snappedWindows
        where window.actualFrame.isApproximatelyEqual(to: window.targetFrame, tolerance: tolerance) {
            occupied.formUnion(window.zoneIDs.intersection(layoutZoneIDs))
        }
        return occupied
    }

    /// 新窗口的目标分区：优先级最高的空闲分区；全满则取优先级最高的分区叠放。没有分区时返回 nil。
    public static func zoneForNewWindow(zones: [Zone], occupied: Set<Zone.ID>) -> Zone? {
        let byPriority = zones.sorted { $0.priority < $1.priority }
        return byPriority.first { !occupied.contains($0.id) } ?? byPriority.first
    }

    /// Splitted 启动时识别已经吸附好的窗口：边框与某个分区、或某两个分区的跨区目标区域误差在 tolerance 内。
    /// 单个分区优先于跨区。
    public static func snapMatching(
        _ windowFrame: CGRect,
        zones: [Zone],
        visibleFrame: CGRect,
        tolerance: CGFloat = defaultTolerance
    ) -> ZoneSpan? {
        let byPriority = zones.sorted { $0.priority < $1.priority }
        for zone in byPriority {
            let zoneFrame = frame(of: zone.rect, in: visibleFrame)
            if windowFrame.isApproximatelyEqual(to: zoneFrame, tolerance: tolerance) {
                return ZoneSpan(frame: zoneFrame, zones: [zone])
            }
        }
        for anchor in byPriority {
            for current in byPriority where current.id != anchor.id {
                let candidate = span(from: anchor, to: current, zones: zones, visibleFrame: visibleFrame)
                if windowFrame.isApproximatelyEqual(to: candidate.frame, tolerance: tolerance) {
                    return candidate
                }
            }
        }
        return nil
    }

    /// 应用没有接受目标大小时，窗口最终应停的位置（PRD 4.2 特殊窗口）。
    /// - 不能调整大小：保持原尺寸居中放进目标区域，并尽量不超出可用区域。
    /// - 能调整大小但应用限制了尺寸（最小尺寸、字符网格）：用应用接受的尺寸，左上角对齐目标区域，允许溢出。
    public static func fittedFrame(
        windowSize: CGSize,
        isResizable: Bool,
        target: CGRect,
        visibleFrame: CGRect
    ) -> CGRect {
        guard !isResizable else { return CGRect(origin: target.origin, size: windowSize) }
        let centeredX = (target.midX - windowSize.width / 2).rounded()
        let centeredY = (target.midY - windowSize.height / 2).rounded()
        // 窗口比可用区域还大时，上限小于下限，结果落在下限，即贴左上角。
        let x = max(min(centeredX, visibleFrame.maxX - windowSize.width), visibleFrame.minX)
        let y = max(min(centeredY, visibleFrame.maxY - windowSize.height), visibleFrame.minY)
        return CGRect(origin: CGPoint(x: x, y: y), size: windowSize)
    }

    /// 窗口所在的显示器，以窗口中心点判断。中心点不在任何显示器上时返回 nil。
    public static func display(for windowFrame: CGRect, among displays: [DisplayGeometry]) -> DisplayGeometry? {
        display(containing: CGPoint(x: windowFrame.midX, y: windowFrame.midY), among: displays)
    }

    /// 点所在的显示器，例如拖动时的光标。
    public static func display(containing point: CGPoint, among displays: [DisplayGeometry]) -> DisplayGeometry? {
        // 显示器首尾相接，用左闭右开的区间，避免点正好落在交界线上时两台都命中。
        displays.first {
            point.x >= $0.frame.minX && point.x < $0.frame.maxX
                && point.y >= $0.frame.minY && point.y < $0.frame.maxY
        }
    }
}
