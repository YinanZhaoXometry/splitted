import AppKit

/// 监听应用启动、退出、隐藏和显示，启动时列出已在运行的应用。只关心普通应用。
@MainActor
final class WorkspaceMonitor {
    /// 发现一个需要跟踪的应用。reason 写进日志：startup、launch 或 activate。
    var onAppeared: ((NSRunningApplication, String) -> Void)?
    var onTerminated: ((pid_t) -> Void)?
    var onHiddenChanged: ((pid_t, Bool) -> Void)?

    private var tokens: [NSObjectProtocol] = []

    static func isTrackable(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular
            && app.processIdentifier != ProcessInfo.processInfo.processIdentifier
            && !app.isTerminated
    }

    func start() {
        guard tokens.isEmpty else { return }
        observe(NSWorkspace.didLaunchApplicationNotification) { monitor, app in
            if Self.isTrackable(app) { monitor.onAppeared?(app, "launch") }
        }
        // 有的应用启动后才把自己改成普通应用，激活时再检查一次。
        observe(NSWorkspace.didActivateApplicationNotification) { monitor, app in
            if Self.isTrackable(app) { monitor.onAppeared?(app, "activate") }
        }
        observe(NSWorkspace.didTerminateApplicationNotification) { monitor, app in
            monitor.onTerminated?(app.processIdentifier)
        }
        observe(NSWorkspace.didHideApplicationNotification) { monitor, app in
            monitor.onHiddenChanged?(app.processIdentifier, true)
        }
        observe(NSWorkspace.didUnhideApplicationNotification) { monitor, app in
            monitor.onHiddenChanged?(app.processIdentifier, false)
        }

        for app in NSWorkspace.shared.runningApplications where Self.isTrackable(app) {
            onAppeared?(app, "startup")
            if app.isHidden { onHiddenChanged?(app.processIdentifier, true) }
        }
    }

    func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens {
            center.removeObserver(token)
        }
        tokens.removeAll()
    }

    private func observe(_ name: Notification.Name, _ handler: @escaping @MainActor (WorkspaceMonitor, NSRunningApplication) -> Void) {
        let token = NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                handler(self, app)
            }
        }
        tokens.append(token)
    }
}
