import CoreGraphics
import Foundation

/// 窗口是怎么被发现的。`reconciler` 说明监听漏掉了这个窗口，是衡量监听可靠性的指标。
enum DiscoverySource: String, Sendable {
    /// 注册监听后立即枚举，或者对账时顺带枚举到的。
    case enumeration
    case notification
    /// 焦点或主窗口变化通知。应用新开窗口时这两个通知通常先于窗口创建通知到达，所以这也是正常途径。
    case focus
    /// 对账时在系统窗口列表里发现的。
    case reconciler
}

/// 应用连接从辅助功能接口读到的一个窗口的状态。
struct WindowSnapshot: Sendable {
    let windowID: CGWindowID
    let element: AXElement
    var subrole: String?
    var isStandard: Bool
    /// 全局坐标；读不到时为 nil。
    var frame: CGRect?
    var isMinimized: Bool
    var isFullScreen: Bool
}

/// 架构 4.2：一个被跟踪的窗口。
struct TrackedWindow {
    let windowID: CGWindowID
    let pid: pid_t
    let bundleID: String?
    let element: AXElement
    var subrole: String?
    var isStandard: Bool
    var frame: CGRect?
    var isMinimized: Bool
    var isFullScreen: Bool
    /// 跟踪开始之后才出现的窗口。跟踪开始时已经存在的窗口（包括其他桌面上和最小化的）为 false，不参与自动归位。
    let isNew: Bool
    let firstSeen: ContinuousClock.Instant

    /// 拖动吸附和自动归位只处理这类窗口：标准窗口，并且不在全屏状态。
    var isManageable: Bool { isStandard && !isFullScreen }
}

/// 当前所有被跟踪窗口的唯一数据源，以窗口编号为键，只在主线程上读写。
@MainActor
final class WindowRegistry {
    private(set) var windows: [CGWindowID: TrackedWindow] = [:]
    /// 被隐藏的应用。它们的窗口不算可见。
    private(set) var hiddenPIDs: Set<pid_t> = []

    var windowIDs: Set<CGWindowID> { Set(windows.keys) }

    subscript(id: CGWindowID) -> TrackedWindow? { windows[id] }

    /// 已经登记过的窗口不覆盖，返回 false。
    @discardableResult
    func insert(_ window: TrackedWindow) -> Bool {
        guard windows[window.windowID] == nil else { return false }
        windows[window.windowID] = window
        return true
    }

    func update(_ id: CGWindowID, _ change: (inout TrackedWindow) -> Void) {
        guard var window = windows[id] else { return }
        change(&window)
        windows[id] = window
    }

    @discardableResult
    func remove(_ id: CGWindowID) -> TrackedWindow? {
        windows.removeValue(forKey: id)
    }

    @discardableResult
    func removeWindows(of pid: pid_t) -> [TrackedWindow] {
        hiddenPIDs.remove(pid)
        let removed = windows.values.filter { $0.pid == pid }
        for window in removed {
            windows.removeValue(forKey: window.windowID)
        }
        return removed
    }

    func setHidden(_ hidden: Bool, pid: pid_t) {
        if hidden {
            hiddenPIDs.insert(pid)
        } else {
            hiddenPIDs.remove(pid)
        }
    }

    func removeAll() {
        windows.removeAll()
        hiddenPIDs.removeAll()
    }
}
