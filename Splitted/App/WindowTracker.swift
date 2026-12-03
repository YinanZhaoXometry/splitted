import AppKit
import ApplicationServices

/// 窗口跟踪（M2）、自动归位（M3）和拖动吸附（M4）的组装：应用监听、辅助功能监听、对账、窗口登记、
/// 归位、吸附校验和事件监听。有辅助功能授权时运行。
@MainActor
final class WindowTracker {
    let registry = WindowRegistry()
    /// 某次辅助功能调用返回 `apiDisabled`，说明授权已被撤销。
    var onAccessibilityDisabled: (() -> Void)?
    /// 没有暂停、自动归位开着。
    var isAutoPlaceEnabled: () -> Bool {
        get { placer.isEnabled }
        set { placer.isEnabled = newValue }
    }
    /// 没有暂停。
    var isDragSnapEnabled: () -> Bool {
        get { drag.isEnabled }
        set { drag.isEnabled = newValue }
    }

    private let hub = AXObserverHub()
    private let workspace = WorkspaceMonitor()
    private let mouse = MouseActivity()
    private let layouts: LayoutStore
    private lazy var reconciler = Reconciler(registry: registry, hub: hub) { [weak self] app in
        self?.hub.track(app, reason: "reconciler")
    }
    private lazy var mover = WindowMover(registry: registry, mouse: mouse)
    private lazy var placer = AutoPlacer(registry: registry, hub: hub, mover: mover, layouts: layouts, mouse: mouse)
    private lazy var drag = DragCoordinator(
        registry: registry, hub: hub, mover: mover, layouts: layouts, mouse: mouse
    ) { [weak self] in
        self?.placer.reloadLayoutsIfChanged()
    }
    #if DEBUG
    private lazy var debugCommands = DebugCommands(registry: registry, layouts: layouts, drag: drag)
    #endif
    /// 跟踪开始时窗口列表里已有的窗口，包括其他桌面上和最小化的。不在其中的窗口才是新窗口。
    private var baseline: Set<CGWindowID> = []
    private var screenObserver: NSObjectProtocol?
    private(set) var isRunning = false

    init(layouts: LayoutStore) {
        self.layouts = layouts
        workspace.onAppeared = { [weak self] app, reason in
            self?.hub.track(app, reason: reason)
        }
        workspace.onTerminated = { [weak self] pid in
            self?.appTerminated(pid)
        }
        workspace.onHiddenChanged = { [weak self] pid, hidden in
            self?.appHiddenChanged(pid, hidden: hidden)
        }
        Task { [weak self, updates = hub.updates] in
            for await update in updates {
                self?.handle(update)
            }
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), AXTimeouts.messaging)
        baseline = Set(WindowList.all().map(\.windowID))
        Diagnostics.record("tracking.started", [
            "baselineWindows": baseline.count, "privateWindowID": WindowIdentity.isPrivateAPIAvailable,
        ])
        for display in DisplayCatalog.current() {
            Diagnostics.record("display.detected", [
                "key": display.key, "frame": display.frame, "visible": display.visibleFrame,
            ])
        }
        placer.reloadLayoutsIfChanged()
        drag.start()
        #if DEBUG
        debugCommands.start()
        #endif
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.placer.revalidate(reason: "screens") }
        }
        workspace.start()
        reconciler.start()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        workspace.stop()
        reconciler.stop()
        placer.reset()
        drag.stop()
        #if DEBUG
        debugCommands.stop()
        #endif
        hub.untrackAll()
        registry.removeAll()
        Diagnostics.record("tracking.stopped")
    }

    private func appTerminated(_ pid: pid_t) {
        guard let connection = hub.connection(for: pid) else { return }
        hub.untrack(pid: pid)
        let removed = registry.removeWindows(of: pid)
        for window in removed {
            placer.windowRemoved(window.windowID)
        }
        Diagnostics.record("app.untracked", ["bundle": connection.bundleID, "pid": pid, "windows": removed.count])
    }

    private func appHiddenChanged(_ pid: pid_t, hidden: Bool) {
        guard let connection = hub.connection(for: pid) else { return }
        registry.setHidden(hidden, pid: pid)
        Diagnostics.record(hidden ? "app.hidden" : "app.shown", ["bundle": connection.bundleID, "pid": pid])
    }

    private func handle(_ update: ConnectionUpdate) {
        guard isRunning, hub.isCurrent(update.connection) else { return }
        let connection = update.connection
        switch update.event {
        case let .windowAdded(snapshot, source):
            windowAdded(snapshot, source: source, connection: connection)
        case let .windowChanged(id, change):
            windowChanged(id, change: change, connection: connection)
        case let .windowRemoved(id, reason):
            guard registry.remove(id) != nil else { return }
            placer.windowRemoved(id)
            Diagnostics.record("window.removed", [
                "bundle": connection.bundleID, "pid": connection.pid, "window": id, "reason": reason.rawValue,
            ])
        case let .unmatched(ids):
            reconciler.noteUnmatched(ids, pid: connection.pid, bundleID: connection.bundleID)
        case .accessibilityDisabled:
            Diagnostics.record("ax.apiDisabled", level: .error, ["bundle": connection.bundleID, "pid": connection.pid])
            onAccessibilityDisabled?()
        }
    }

    private func windowAdded(_ snapshot: WindowSnapshot, source: DiscoverySource, connection: AppConnection) {
        let isNew = !baseline.contains(snapshot.windowID)
        let window = TrackedWindow(
            windowID: snapshot.windowID,
            pid: connection.pid,
            bundleID: connection.bundleID,
            element: snapshot.element,
            subrole: snapshot.subrole,
            isStandard: snapshot.isStandard,
            frame: snapshot.frame,
            isMinimized: snapshot.isMinimized,
            isFullScreen: snapshot.isFullScreen,
            isNew: isNew,
            firstSeen: .now
        )
        guard registry.insert(window) else { return }
        Diagnostics.record("window.discovered", [
            "bundle": connection.bundleID, "pid": connection.pid, "window": snapshot.windowID,
            "source": source.rawValue, "new": isNew, "standard": snapshot.isStandard,
            "subrole": snapshot.subrole, "frame": snapshot.frame,
            "minimized": snapshot.isMinimized ? true : nil, "fullScreen": snapshot.isFullScreen ? true : nil,
        ])
        // 新窗口要靠对账才发现，说明监听漏了。这条日志的数量衡量监听可靠性。
        if isNew, source == .reconciler {
            Diagnostics.record("window.notificationMissed", level: .warning, [
                "bundle": connection.bundleID, "pid": connection.pid, "window": snapshot.windowID, "source": source.rawValue,
            ])
        }
        placer.windowAppeared(snapshot.windowID)
    }

    private func windowChanged(_ id: CGWindowID, change: WindowChange, connection: AppConnection) {
        guard let window = registry[id] else { return }
        let fields: KeyValuePairs<String, Any?>
        switch change {
        case let .frame(frame):
            registry.update(id) { $0.frame = frame }
            Diagnostics.record("window.frame", level: .debug, ["pid": connection.pid, "window": id, "frame": frame])
            return
        case let .minimized(minimized):
            guard window.isMinimized != minimized else { return }
            registry.update(id) { $0.isMinimized = minimized }
            fields = ["bundle": connection.bundleID, "pid": connection.pid, "window": id, "minimized": minimized]
        case let .fullScreen(fullScreen):
            guard window.isFullScreen != fullScreen else { return }
            registry.update(id) { $0.isFullScreen = fullScreen }
            fields = ["bundle": connection.bundleID, "pid": connection.pid, "window": id, "fullScreen": fullScreen]
        case let .classified(isStandard, subrole):
            guard window.isStandard != isStandard else { return }
            registry.update(id) {
                $0.isStandard = isStandard
                $0.subrole = subrole
            }
            fields = ["bundle": connection.bundleID, "pid": connection.pid, "window": id, "standard": isStandard, "subrole": subrole]
            Diagnostics.record("window.changed", fields)
            if isStandard { placer.windowAppeared(id) }
            return
        }
        Diagnostics.record("window.changed", fields)
    }
}
