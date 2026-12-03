import AppKit
import SplittedCore

/// 每 2 秒用系统窗口列表对账（架构 7.3）：补上漏掉的窗口，清理已经消失的窗口，
/// 并开始跟踪那些有窗口、却没收到启动通知的应用。
@MainActor
final class Reconciler {
    static let interval: TimeInterval = 2
    /// 同一个窗口在辅助功能接口里连续这么多次找不到，就不再找，直到它从窗口列表消失。
    static let lookupLimit = 3

    private let registry: WindowRegistry
    private let hub: AXObserverHub
    private let trackApp: (NSRunningApplication) -> Void
    private var timer: Timer?
    private var lookupFailures: [CGWindowID: Int] = [:]
    private var ignored: Set<CGWindowID> = []

    init(registry: WindowRegistry, hub: AXObserverHub, trackApp: @escaping (NSRunningApplication) -> Void) {
        self.registry = registry
        self.hub = hub
        self.trackApp = trackApp
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        lookupFailures.removeAll()
        ignored.removeAll()
    }

    func reconcile() {
        let entries = WindowList.all()
        let plan = ReconcilePlan.make(
            entries: entries,
            trackedWindows: registry.windowIDs,
            trackedPIDs: hub.trackedPIDs,
            excludedPIDs: [ProcessInfo.processInfo.processIdentifier],
            ignoredWindowIDs: ignored
        )

        for pid in plan.untrackedPIDs {
            if let app = NSRunningApplication(processIdentifier: pid), WorkspaceMonitor.isTrackable(app) {
                trackApp(app)
            }
        }
        for (pid, ids) in plan.missing {
            hub.connection(for: pid)?.send(.reconcile(missing: ids))
        }

        var vanishedByPID: [pid_t: [CGWindowID]] = [:]
        for id in plan.vanished {
            guard let window = registry[id] else { continue }
            vanishedByPID[window.pid, default: []].append(id)
        }
        for (pid, ids) in vanishedByPID {
            if let connection = hub.connection(for: pid) {
                connection.send(.confirmVanished(ids))
            } else {
                for id in ids { registry.remove(id) }
            }
        }

        let listed = Set(entries.map(\.windowID))
        ignored.formIntersection(listed)
        lookupFailures = lookupFailures.filter { listed.contains($0.key) }
    }

    /// 连接报告：要找的窗口在辅助功能接口里没找到。
    func noteUnmatched(_ ids: [CGWindowID], pid: pid_t, bundleID: String?) {
        for id in ids {
            let failures = lookupFailures[id, default: 0] + 1
            lookupFailures[id] = failures
            guard failures >= Self.lookupLimit else { continue }
            lookupFailures.removeValue(forKey: id)
            ignored.insert(id)
            Diagnostics.record("reconciler.unmatched", level: .warning, [
                "bundle": bundleID, "pid": pid, "window": id, "lookups": failures,
                "frame": WindowList.entry(for: id)?.frame,
            ])
        }
    }
}
