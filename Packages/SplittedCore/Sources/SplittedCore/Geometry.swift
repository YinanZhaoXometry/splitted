import CoreGraphics

extension CGRect {
    /// 四条边与 other 的误差都不超过 tolerance。
    public func isApproximatelyEqual(to other: CGRect, tolerance: CGFloat) -> Bool {
        abs(minX - other.minX) <= tolerance
            && abs(minY - other.minY) <= tolerance
            && abs(maxX - other.maxX) <= tolerance
            && abs(maxY - other.maxY) <= tolerance
    }

    /// 包含边界在内的命中判断。相邻分区共用的边算作两边都命中，再由调用方决定取哪一个。
    func containsIncludingEdges(_ point: CGPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }

    /// 有面积大于零的重叠部分。只是共用一条边不算重叠。
    func overlapsWithArea(_ other: CGRect) -> Bool {
        min(maxX, other.maxX) > max(minX, other.minX)
            && min(maxY, other.maxY) > max(minY, other.minY)
    }

    var area: CGFloat { width * height }
}

/// 全局坐标（左上角原点、以主显示器为基准，辅助功能接口和系统窗口列表用这种）
/// 与 AppKit 坐标（左下角原点，`NSScreen` 和 `NSWindow` 用这种）之间的换算。
/// 应用里只有 `DisplayCatalog` 调用这里，其他地方一律使用全局坐标。
public enum ScreenCoordinates {
    /// 两个方向的换算公式相同：y' = 主显示器高度 - y - 高度。
    public static func flip(_ rect: CGRect, primaryDisplayHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryDisplayHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    public static func flip(_ point: CGPoint, primaryDisplayHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryDisplayHeight - point.y)
    }
}

/// 一台显示器在全局坐标下的位置。
public struct DisplayGeometry: Equatable, Sendable {
    public var key: String
    /// 整块屏幕。
    public var frame: CGRect
    /// 去掉菜单栏和 Dock 之后的可用区域，分区画在这里面。
    public var visibleFrame: CGRect

    public init(key: String, frame: CGRect, visibleFrame: CGRect) {
        self.key = key
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

public enum DisplayKey {
    /// 显示器 UUID 可用时用 UUID，否则用 "size:宽x高"（pt，取整）。
    public static func make(uuid: String?, size: CGSize) -> String {
        if let uuid, !uuid.isEmpty { return uuid }
        return "size:\(Int(size.width.rounded()))x\(Int(size.height.rounded()))"
    }
}
