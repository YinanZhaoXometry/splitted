import Foundation
import SplittedCore

/// 读写 `~/Library/Application Support/Splitted/layouts.json`，按显示器查找布局。
/// 布局编辑器（M5）之前布局是手写的，所以文件被改过就重新读，不需要重启 Splitted。
@MainActor
final class LayoutStore {
    static let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Splitted/layouts.json")

    private(set) var layouts = LayoutsFile.defaultValue
    private let store = JSONFileStore<LayoutsFile>(url: fileURL)
    private var loadedModificationDate: Date?
    private var hasLoaded = false

    /// 文件第一次读取，或者被改过之后重新读取，返回是否读了。
    @discardableResult
    func reloadIfChanged() -> Bool {
        let modified = try? FileManager.default.attributesOfItem(atPath: Self.fileURL.path)[.modificationDate] as? Date
        guard !hasLoaded || modified != loadedModificationDate else { return false }
        hasLoaded = true
        loadedModificationDate = modified
        let result = store.load()
        var layouts = result.document
        var repaired = 0
        for index in layouts.displays.indices {
            let zones = layouts.displays[index].layout.zones
            let fixed = LayoutEditing.repaired(zones)
            if fixed != zones {
                repaired += 1
                layouts.displays[index].layout.zones = fixed
            }
        }
        self.layouts = layouts
        Diagnostics.record("layouts.loaded", level: result.problems.isEmpty ? .info : .warning, [
            "source": "\(result.source)", "displays": layouts.displays.count,
            "zones": layouts.displays.map { "\($0.displayKey):\($0.layout.zones.count)" }.joined(separator: ","),
            "repaired": repaired > 0 ? repaired : nil,
            "problems": result.problems.isEmpty ? nil : result.problems.joined(separator: "; "),
        ])
        return true
    }
}
