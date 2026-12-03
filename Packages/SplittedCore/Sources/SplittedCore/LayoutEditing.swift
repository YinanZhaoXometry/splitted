import CoreGraphics
import Foundation

/// 拖动分区时可以抓住的边，四角是两条边的组合。
public struct ResizeHandle: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let left = ResizeHandle(rawValue: 1 << 0)
    public static let right = ResizeHandle(rawValue: 1 << 1)
    public static let top = ResizeHandle(rawValue: 1 << 2)
    public static let bottom = ResizeHandle(rawValue: 1 << 3)

    public static let topLeft: ResizeHandle = [.top, .left]
    public static let topRight: ResizeHandle = [.top, .right]
    public static let bottomLeft: ResizeHandle = [.bottom, .left]
    public static let bottomRight: ResizeHandle = [.bottom, .right]
}

/// 一次编辑操作的结果。
public struct EditResult: Equatable, Sendable {
    public var rect: CGRect
    /// 这次对齐上的竖向参考线的 x，供编辑器画出来。
    public var verticalGuides: [CGFloat]
    /// 这次对齐上的横向参考线的 y。
    public var horizontalGuides: [CGFloat]

    public init(rect: CGRect, verticalGuides: [CGFloat] = [], horizontalGuides: [CGFloat] = []) {
        self.rect = rect
        self.verticalGuides = verticalGuides
        self.horizontalGuides = horizontalGuides
    }
}

/// 布局编辑器的编辑规则（PRD 4.1）。
///
/// 优先级函数直接处理 `[Zone]`。几何函数用编辑坐标：以可用区域左上角为原点、单位 pt，
/// `bounds` 是可用区域的大小。编辑器打开时用 `editingRect` 换成编辑坐标，保存时用 `normalizedRect` 换回比例坐标。
public enum LayoutEditing {
    public static let maxZoneCount = 16
    public static let minZoneSize: CGFloat = 100
    public static let snapDistance: CGFloat = 8

    // MARK: - 优先级

    /// 新建分区，优先级为当前最大值加 1。分区数已到上限时返回 nil。
    public static func adding(_ rect: NormalizedRect, to zones: [Zone], id: UUID = UUID()) -> [Zone]? {
        guard zones.count < maxZoneCount else { return nil }
        let priority = (zones.map(\.priority).max() ?? 0) + 1
        return zones + [Zone(id: id, rect: rect, priority: priority)]
    }

    /// 删除分区，其余分区的优先级重新连续编号。
    public static func removing(_ id: Zone.ID, from zones: [Zone]) -> [Zone] {
        renumbered(zones.filter { $0.id != id })
    }

    /// 点击优先级数字选新值：原来持有这个值的分区与它互换。
    public static func setting(priority: Int, of id: Zone.ID, in zones: [Zone]) -> [Zone] {
        guard let index = zones.firstIndex(where: { $0.id == id }), (1...zones.count).contains(priority) else {
            return zones
        }
        var result = zones
        if let holder = zones.firstIndex(where: { $0.priority == priority }) {
            result[holder].priority = zones[index].priority
        }
        result[index].priority = priority
        return result
    }

    /// 右键“设为最高优先级”：它变成 1，原来排在它前面的分区各往后挪一位。
    public static func makingHighest(_ id: Zone.ID, in zones: [Zone]) -> [Zone] {
        reordering(id, toFront: true, in: zones)
    }

    /// 右键“设为最低优先级”：它变成 N，原来排在它后面的分区各往前挪一位。
    public static func makingLowest(_ id: Zone.ID, in zones: [Zone]) -> [Zone] {
        reordering(id, toFront: false, in: zones)
    }

    /// 按现有优先级排序后重新编号为 1...N，优先级相同的按数组顺序。数组本身的顺序不变。
    public static func renumbered(_ zones: [Zone]) -> [Zone] {
        let order = zones.indices.sorted { (zones[$0].priority, $0) < (zones[$1].priority, $1) }
        var result = zones
        for (rank, index) in order.enumerated() {
            result[index].priority = rank + 1
        }
        return result
    }

    /// 修复读进来的布局：去掉尺寸无效的分区，把分区收进可用区域，最多保留 16 个，重新编号。
    public static func repaired(_ zones: [Zone]) -> [Zone] {
        let valid = zones.compactMap { zone -> Zone? in
            let r = zone.rect
            guard [r.x, r.y, r.width, r.height].allSatisfy(\.isFinite), r.width > 0, r.height > 0 else { return nil }
            let width = min(r.width, 1)
            let height = min(r.height, 1)
            var fixed = zone
            fixed.rect = NormalizedRect(
                x: min(max(r.x, 0), 1 - width),
                y: min(max(r.y, 0), 1 - height),
                width: width,
                height: height
            )
            return fixed
        }
        let kept = Set(renumbered(valid).filter { $0.priority <= maxZoneCount }.map(\.id))
        return renumbered(valid.filter { kept.contains($0.id) })
    }

    private static func reordering(_ id: Zone.ID, toFront: Bool, in zones: [Zone]) -> [Zone] {
        guard zones.contains(where: { $0.id == id }) else { return zones }
        var order = renumbered(zones).sorted { $0.priority < $1.priority }.map(\.id)
        order.removeAll { $0 == id }
        order.insert(id, at: toFront ? 0 : order.endIndex)
        return zones.map { zone in
            var updated = zone
            updated.priority = order.firstIndex(of: zone.id)! + 1
            return updated
        }
    }

    // MARK: - 坐标

    public static func editingRect(_ rect: NormalizedRect, in bounds: CGSize) -> CGRect {
        ZoneEngine.frame(of: rect, in: CGRect(origin: .zero, size: bounds))
    }

    public static func normalizedRect(_ rect: CGRect, in bounds: CGSize) -> NormalizedRect {
        NormalizedRect(
            x: rect.minX / bounds.width,
            y: rect.minY / bounds.height,
            width: rect.width / bounds.width,
            height: rect.height / bounds.height
        )
    }

    // MARK: - 几何

    /// 在空白处按住拖动新建分区。起点固定，终点一侧的边跟随光标；不足最小尺寸时朝拖动方向补足。
    /// `others` 是其他分区在编辑坐标下的边框；`snaps` 为 false 表示按住了 Command，不自动对齐。
    public static func creating(
        from start: CGPoint,
        to end: CGPoint,
        others: [CGRect],
        in bounds: CGSize,
        snaps: Bool = true
    ) -> EditResult {
        let guides = snapGuides(others: others, in: bounds, enabled: snaps)
        let towardRight = end.x >= start.x
        let towardBottom = end.y >= start.y
        // 起点离屏幕边缘太近、放不下最小尺寸时，把起点往里挪。
        let anchorX = clamp(
            snapped(start.x, to: guides.xs),
            towardRight ? 0 : minZoneSize,
            towardRight ? bounds.width - minZoneSize : bounds.width
        )
        let anchorY = clamp(
            snapped(start.y, to: guides.ys),
            towardBottom ? 0 : minZoneSize,
            towardBottom ? bounds.height - minZoneSize : bounds.height
        )
        let seed = CGRect(x: anchorX, y: anchorY, width: 0, height: 0)
        let handle: ResizeHandle = [towardRight ? .right : .left, towardBottom ? .bottom : .top]
        let rect = resizedRect(seed, handle: handle, to: end, guides: guides, in: bounds)
        return EditResult(
            rect: rect,
            verticalGuides: matching([rect.minX, rect.maxX], guides.xs),
            horizontalGuides: matching([rect.minY, rect.maxY], guides.ys)
        )
    }

    /// 拖动分区内部移动分区。分区不会超出可用区域。
    public static func moving(
        _ rect: CGRect,
        by offset: CGSize,
        others: [CGRect],
        in bounds: CGSize,
        snaps: Bool = true
    ) -> EditResult {
        let guides = snapGuides(others: others, in: bounds, enabled: snaps)
        var moved = rect.offsetBy(dx: offset.width, dy: offset.height)
        moved.origin.x = clamp(moved.minX, 0, bounds.width - moved.width)
        moved.origin.y = clamp(moved.minY, 0, bounds.height - moved.height)
        let clamped = moved
        let dx = snapOffset(edges: [clamped.minX, clamped.maxX], to: guides.xs) { delta in
            clamped.minX + delta >= 0 && clamped.maxX + delta <= bounds.width
        }
        let dy = snapOffset(edges: [clamped.minY, clamped.maxY], to: guides.ys) { delta in
            clamped.minY + delta >= 0 && clamped.maxY + delta <= bounds.height
        }
        moved = clamped.offsetBy(dx: dx, dy: dy)
        return EditResult(
            rect: moved,
            verticalGuides: matching([moved.minX, moved.maxX], guides.xs),
            horizontalGuides: matching([moved.minY, moved.maxY], guides.ys)
        )
    }

    /// 拖动分区边缘或四角调整大小。`point` 是被拖动的边应到的位置。不小于最小尺寸，不超出可用区域。
    public static func resizing(
        _ rect: CGRect,
        handle: ResizeHandle,
        to point: CGPoint,
        others: [CGRect],
        in bounds: CGSize,
        snaps: Bool = true
    ) -> EditResult {
        let guides = snapGuides(others: others, in: bounds, enabled: snaps)
        let resized = resizedRect(rect, handle: handle, to: point, guides: guides, in: bounds)
        var movingXs: [CGFloat] = []
        if handle.contains(.left) { movingXs.append(resized.minX) }
        if handle.contains(.right) { movingXs.append(resized.maxX) }
        var movingYs: [CGFloat] = []
        if handle.contains(.top) { movingYs.append(resized.minY) }
        if handle.contains(.bottom) { movingYs.append(resized.maxY) }
        return EditResult(
            rect: resized,
            verticalGuides: matching(movingXs, guides.xs),
            horizontalGuides: matching(movingYs, guides.ys)
        )
    }

    private static func resizedRect(
        _ rect: CGRect,
        handle: ResizeHandle,
        to point: CGPoint,
        guides: (xs: [CGFloat], ys: [CGFloat]),
        in bounds: CGSize
    ) -> CGRect {
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        if handle.contains(.left) {
            minX = clamp(snapped(point.x, to: guides.xs), 0, maxX - minZoneSize)
        } else if handle.contains(.right) {
            maxX = clamp(snapped(point.x, to: guides.xs), minX + minZoneSize, bounds.width)
        }
        if handle.contains(.top) {
            minY = clamp(snapped(point.y, to: guides.ys), 0, maxY - minZoneSize)
        } else if handle.contains(.bottom) {
            maxY = clamp(snapped(point.y, to: guides.ys), minY + minZoneSize, bounds.height)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 对齐参考线：其他分区的边、可用区域的边缘和中线。
    private static func snapGuides(
        others: [CGRect],
        in bounds: CGSize,
        enabled: Bool
    ) -> (xs: [CGFloat], ys: [CGFloat]) {
        guard enabled else { return ([], []) }
        var xs: [CGFloat] = [0, bounds.width / 2, bounds.width]
        var ys: [CGFloat] = [0, bounds.height / 2, bounds.height]
        for other in others {
            xs += [other.minX, other.maxX]
            ys += [other.minY, other.maxY]
        }
        return (xs, ys)
    }

    private static func snapped(_ value: CGFloat, to guides: [CGFloat]) -> CGFloat {
        guides
            .filter { abs($0 - value) <= snapDistance }
            .min { abs($0 - value) < abs($1 - value) } ?? value
    }

    /// 几条边里离参考线最近的那条对齐过去所需的位移；没有可对齐的就是 0。
    private static func snapOffset(
        edges: [CGFloat],
        to guides: [CGFloat],
        allowed: (CGFloat) -> Bool
    ) -> CGFloat {
        edges
            .flatMap { edge -> [CGFloat] in guides.map { $0 - edge } }
            .filter { abs($0) <= snapDistance && allowed($0) }
            .min { abs($0) < abs($1) } ?? 0
    }

    private static func matching(_ edges: [CGFloat], _ guides: [CGFloat]) -> [CGFloat] {
        Set(guides.filter { guide in edges.contains { abs($0 - guide) < 0.001 } }).sorted()
    }

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        max(min(value, upper), lower)
    }
}

/// 布局编辑器工具栏里的模板。优先级按阅读顺序：从左到右、从上到下。
public enum LayoutTemplate: String, CaseIterable, Sendable {
    case twoColumns
    case threeColumns
    /// 左 2/3，右侧上下两格。
    case mainLeftTwoRight
    case quadrants

    public func makeZones() -> [Zone] {
        let rects: [NormalizedRect] = switch self {
        case .twoColumns:
            [
                NormalizedRect(x: 0, y: 0, width: 0.5, height: 1),
                NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 1),
            ]
        case .threeColumns:
            [
                NormalizedRect(x: 0, y: 0, width: 1.0 / 3, height: 1),
                NormalizedRect(x: 1.0 / 3, y: 0, width: 1.0 / 3, height: 1),
                NormalizedRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1),
            ]
        case .mainLeftTwoRight:
            [
                NormalizedRect(x: 0, y: 0, width: 2.0 / 3, height: 1),
                NormalizedRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 0.5),
                NormalizedRect(x: 2.0 / 3, y: 0.5, width: 1.0 / 3, height: 0.5),
            ]
        case .quadrants:
            [
                NormalizedRect(x: 0, y: 0, width: 0.5, height: 0.5),
                NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 0.5),
                NormalizedRect(x: 0, y: 0.5, width: 0.5, height: 0.5),
                NormalizedRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
            ]
        }
        return rects.enumerated().map { Zone(rect: $0.element, priority: $0.offset + 1) }
    }
}
