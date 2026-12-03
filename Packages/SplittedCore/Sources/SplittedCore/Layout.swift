import Foundation

/// 相对显示器可用区域的比例坐标，原点在左上角，取值 0...1。
public struct NormalizedRect: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct Zone: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var rect: NormalizedRect
    /// 1 为最高，同一布局内从 1 开始连续且不重复。
    public var priority: Int

    public init(id: UUID = UUID(), rect: NormalizedRect, priority: Int) {
        self.id = id
        self.rect = rect
        self.priority = priority
    }
}

public struct Layout: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var zones: [Zone]

    public init(id: UUID = UUID(), name: String, zones: [Zone]) {
        self.id = id
        self.name = name
        self.zones = zones
    }
}

/// 1.0 每台显示器一个布局；P1 支持多个布局时改为 layouts 数组加 activeLayoutID。
public struct DisplayLayout: Codable, Hashable, Sendable {
    /// 显示器 UUID 可用时用 UUID，否则用 "size:宽x高" 作为后备键。
    public var displayKey: String
    public var layout: Layout

    public init(displayKey: String, layout: Layout) {
        self.displayKey = displayKey
        self.layout = layout
    }
}

public struct LayoutsFile: Codable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var displays: [DisplayLayout]

    public init(schemaVersion: Int = LayoutsFile.currentSchemaVersion, displays: [DisplayLayout]) {
        self.schemaVersion = schemaVersion
        self.displays = displays
    }

    public func layout(forDisplayKey key: String) -> Layout? {
        displays.first { $0.displayKey == key }?.layout
    }

    /// 替换或新增这台显示器的布局；传 nil 删除。
    public mutating func setLayout(_ layout: Layout?, forDisplayKey key: String) {
        let index = displays.firstIndex { $0.displayKey == key }
        switch (layout, index) {
        case let (layout?, index?): displays[index].layout = layout
        case let (layout?, nil): displays.append(DisplayLayout(displayKey: key, layout: layout))
        case let (nil, index?): displays.remove(at: index)
        case (nil, nil): break
        }
    }
}
