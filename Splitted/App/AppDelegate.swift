import AppKit

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let state = AppState()
    private let permission = AccessibilityPermission()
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
        state.isAccessibilityTrusted = permission.isTrusted
        Diagnostics.app.info("Launched, accessibility trusted: \(self.permission.isTrusted, privacy: .public)")

        permission.onChange = { [weak self] isTrusted in
            self?.accessibilityChanged(isTrusted: isTrusted)
        }
        permission.startMonitoring()

        statusMenu.refresh()
        if !permission.isTrusted {
            showPermissionGuide()
        }
    }

    private func accessibilityChanged(isTrusted: Bool) {
        Diagnostics.permissions.notice("Accessibility trusted changed to \(isTrusted, privacy: .public)")
        state.isAccessibilityTrusted = isTrusted
        statusMenu.refresh()
        if isTrusted {
            permissionWindow.close()
        } else {
            showPermissionGuide()
        }
    }

    private func showPermissionGuide() {
        permissionWindow.show()
    }
}
