import AppKit

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let state = AppState()
    private let permission = AccessibilityPermission()
    private let tracker = WindowTracker()
    private lazy var statusMenu = StatusMenuController(
        state: state,
        showPermissionGuide: { [weak self] in self?.showPermissionGuide() }
    )
    private lazy var permissionWindow = PermissionWindowController(
        bundleID: Bundle.main.bundleIdentifier ?? "",
        openSystemSettings: { [weak self] in self?.permission.requestAccess() }
    )

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let info = Bundle.main.infoDictionary
        Diagnostics.record("app.launched", [
            "version": info?["CFBundleShortVersionString"], "build": info?["CFBundleVersion"],
            "os": ProcessInfo.processInfo.operatingSystemVersionString, "trusted": permission.isTrusted,
        ])
        state.isAccessibilityTrusted = permission.isTrusted

        permission.onChange = { [weak self] isTrusted in
            self?.accessibilityChanged(isTrusted: isTrusted)
        }
        permission.startMonitoring()
        // 授权在运行中被撤销时，辅助功能调用会先于每秒一次的检测发现。
        tracker.onAccessibilityDisabled = { [weak self] in
            self?.permission.refresh()
        }

        statusMenu.refresh()
        if permission.isTrusted {
            tracker.start()
        } else {
            showPermissionGuide()
        }
    }

    private func accessibilityChanged(isTrusted: Bool) {
        Diagnostics.record("permission.changed", level: .notice, ["trusted": isTrusted])
        state.isAccessibilityTrusted = isTrusted
        statusMenu.refresh()
        if isTrusted {
            permissionWindow.close()
            tracker.start()
        } else {
            tracker.stop()
            showPermissionGuide()
        }
    }

    private func showPermissionGuide() {
        permissionWindow.show()
    }
}
