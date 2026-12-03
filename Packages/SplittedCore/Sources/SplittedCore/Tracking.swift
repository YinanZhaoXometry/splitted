import CoreGraphics
import Foundation

/// 系统窗口列表（`CGWindowListCopyWindowInfo`）里的一项。窗口列表由窗口服务器直接返回，不经过目标应用。
public struct WindowListEntry: Equatable, Sendable {
    public var windowID: CGWindowID
    public var pid: pid_t
    public var layer: Int
    /// 全局坐标。
    public var frame: CGRect
    /// 在当前桌面上可见。最小化、隐藏、在其他桌面上的窗口为 false。
    public var isOnScreen: Bool
    public var alpha: Double
    /// 没有屏幕录制权限时系统不返回标题，为 nil。
    public var title: String?

    public init(
        windowID: CGWindowID,
        pid: pid_t,
        layer: Int,
        frame: CGRect,
        isOnScreen: Bool,
        alpha: Double = 1,
        title: String? = nil
    ) {
        self.windowID = windowID
        self.pid = pid
        self.layer = layer
        self.frame = frame
        self.isOnScreen = isOnScreen
        self.alpha = alpha
        self.title = title
    }
}

/// 标准窗口的判定（架构 6.1 第 2 点）。
/// 全屏是窗口会进出的状态而不是窗口的种类，不在这里判断；调用方另外排除全屏窗口。
public enum WindowClassifier {
    public static let standardRole = "AXWindow"
    public static let standardSubrole = "AXStandardWindow"

    /// hasWindowButtons：有关闭、最小化、缩放按钮中的至少一个。“打开”面板这类窗口子角色也是标准窗口，
    /// 但三个按钮都没有。layer 为 nil 表示窗口还没出现在系统窗口列表里，这时不以层级否决。
    public static func isStandard(role: String?, subrole: String?, isModal: Bool, hasWindowButtons: Bool, layer: Int?) -> Bool {
        role == standardRole
            && subrole == standardSubrole
            && !isModal
            && hasWindowButtons
            && (layer ?? 0) == 0
    }
}

/// 私有函数 `_AXUIElementGetWindow` 不可用时，靠进程号、边框和标题在窗口列表里找窗口编号（架构 8.1）。
public enum WindowIDMatcher {
    public static let frameTolerance: CGFloat = 1

    /// 只在结果唯一时返回；有多个候选且标题也分不开时返回 nil，宁可不认也不认错。
    public static func match(
        pid: pid_t,
        frame: CGRect,
        title: String?,
        in entries: [WindowListEntry],
        excluding known: Set<CGWindowID>
    ) -> CGWindowID? {
        let candidates = entries.filter {
            $0.pid == pid
                && $0.layer == 0
                && !known.contains($0.windowID)
                && $0.frame.isApproximatelyEqual(to: frame, tolerance: frameTolerance)
        }
        if candidates.count == 1 { return candidates[0].windowID }
        guard let title, !title.isEmpty else { return nil }
        let titled = candidates.filter { $0.title == title }
        return titled.count == 1 ? titled[0].windowID : nil
    }
}

/// 给应用注册 `AXObserver` 失败后的重试节奏（架构 7.1）：50、100、200、400、800 毫秒，之后每 1 秒，最长 30 秒。
public enum ObserverRetryPolicy {
    public static let backoff: [Duration] = [.milliseconds(50), .milliseconds(100), .milliseconds(200), .milliseconds(400), .milliseconds(800)]
    public static let steadyInterval: Duration = .seconds(1)
    public static let giveUpAfter: Duration = .seconds(30)

    /// 第 attempt 次（从 1 开始）尝试失败后，等多久再试；返回 nil 表示放弃，交给对账兜底。
    /// elapsed 是从第一次尝试开始到现在的时间。
    public static func delay(afterAttempt attempt: Int, elapsed: Duration) -> Duration? {
        let next = attempt <= backoff.count ? backoff[attempt - 1] : steadyInterval
        return elapsed + next <= giveUpAfter ? next : nil
    }
}

/// 一次对账（架构 7.3）要做的事。
public struct ReconcilePlan: Equatable, Sendable {
    /// 当前桌面上可见、却还没登记的窗口，按进程号分组。只包括已在跟踪的应用。
    public var missing: [pid_t: [CGWindowID]]
    /// 有可见窗口、但还没开始跟踪的进程。是否属于普通应用由调用方判断。
    public var untrackedPIDs: Set<pid_t>
    /// 已登记、但在窗口列表里（包括其他桌面和最小化的窗口）已经找不到的窗口，需要再用辅助功能确认。
    public var vanished: Set<CGWindowID>

    public init(missing: [pid_t: [CGWindowID]] = [:], untrackedPIDs: Set<pid_t> = [], vanished: Set<CGWindowID> = []) {
        self.missing = missing
        self.untrackedPIDs = untrackedPIDs
        self.vanished = vanished
    }

    /// 比这更小的窗口不当作漏掉的标准窗口，避免应用的隐形辅助窗口每 2 秒触发一次查找。
    public static let minimumWindowSize: CGFloat = 50

    /// - Parameters:
    ///   - entries: 包含所有桌面的完整窗口列表。
    ///   - trackedWindows: 已登记的窗口及其进程号。
    ///   - trackedPIDs: 已在跟踪的应用。
    ///   - excludedPIDs: 永不跟踪的进程，例如 Splitted 自己。
    ///   - ignoredWindowIDs: 多次查找都对应不到辅助功能窗口、暂时不再查找的窗口。
    public static func make(
        entries: [WindowListEntry],
        trackedWindows: Set<CGWindowID>,
        trackedPIDs: Set<pid_t>,
        excludedPIDs: Set<pid_t>,
        ignoredWindowIDs: Set<CGWindowID>
    ) -> ReconcilePlan {
        var plan = ReconcilePlan()
        for entry in entries where isCandidate(entry) {
            guard !excludedPIDs.contains(entry.pid),
                  !trackedWindows.contains(entry.windowID),
                  !ignoredWindowIDs.contains(entry.windowID) else { continue }
            if trackedPIDs.contains(entry.pid) {
                plan.missing[entry.pid, default: []].append(entry.windowID)
            } else {
                plan.untrackedPIDs.insert(entry.pid)
            }
        }
        let listed = Set(entries.map(\.windowID))
        plan.vanished = trackedWindows.subtracting(listed)
        return plan
    }

    private static func isCandidate(_ entry: WindowListEntry) -> Bool {
        entry.isOnScreen
            && entry.layer == 0
            && entry.alpha > 0
            && entry.frame.width >= minimumWindowSize
            && entry.frame.height >= minimumWindowSize
    }
}
