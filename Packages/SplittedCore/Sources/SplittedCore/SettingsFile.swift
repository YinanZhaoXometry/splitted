import Foundation

/// `settings.json` 的内容。读取时缺少的字段用默认值，这样同一版本内新增设置项不需要迁移。
public struct SettingsFile: VersionedDocument, Hashable {
    public static let currentSchemaVersion = 1
    public static let defaultValue = SettingsFile()

    public var schemaVersion: Int
    public var paused: Bool
    public var autoPlaceEnabled: Bool
    public var launchAtLogin: Bool
    public var excludedBundleIDs: [String]
    /// 拖动时分区面板的不透明度，0...1。
    public var overlayOpacity: Double
    /// nil 表示跟随系统强调色。
    public var highlightColorHex: String?
    public var verboseLogging: Bool

    public init(
        schemaVersion: Int = SettingsFile.currentSchemaVersion,
        paused: Bool = false,
        autoPlaceEnabled: Bool = true,
        launchAtLogin: Bool = true,
        excludedBundleIDs: [String] = [],
        overlayOpacity: Double = 0.3,
        highlightColorHex: String? = nil,
        verboseLogging: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.paused = paused
        self.autoPlaceEnabled = autoPlaceEnabled
        self.launchAtLogin = launchAtLogin
        self.excludedBundleIDs = excludedBundleIDs
        self.overlayOpacity = overlayOpacity
        self.highlightColorHex = highlightColorHex
        self.verboseLogging = verboseLogging
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = SettingsFile()
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? defaults.paused
        autoPlaceEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoPlaceEnabled) ?? defaults.autoPlaceEnabled
        launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? defaults.launchAtLogin
        excludedBundleIDs = try container.decodeIfPresent([String].self, forKey: .excludedBundleIDs)
            ?? defaults.excludedBundleIDs
        overlayOpacity = try container.decodeIfPresent(Double.self, forKey: .overlayOpacity) ?? defaults.overlayOpacity
        highlightColorHex = try container.decodeIfPresent(String.self, forKey: .highlightColorHex)
        verboseLogging = try container.decodeIfPresent(Bool.self, forKey: .verboseLogging) ?? defaults.verboseLogging
    }
}
