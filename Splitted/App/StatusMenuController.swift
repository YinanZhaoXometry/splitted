import AppKit

@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let state: AppState
    private let showPermissionGuide: () -> Void
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()

    private lazy var permissionItem = makeItem(String(localized: "Accessibility Access Required…"), #selector(permissionItemClicked))
    private lazy var permissionSeparator = NSMenuItem.separator()
    private lazy var pauseItem = makeItem("", #selector(togglePause))
    private lazy var autoPlaceItem = makeItem(String(localized: "Auto-Place New Windows"), #selector(toggleAutoPlace))
    private lazy var editLayoutItem = makeItem(String(localized: "Edit Layout"), nil)
    private lazy var settingsItem = makeItem(String(localized: "Settings…"), nil, keyEquivalent: ",")
    private lazy var diagnosticsItem = makeItem(String(localized: "Open Diagnostic Log"), #selector(revealDiagnosticLog))
    private lazy var aboutItem = makeItem(String(localized: "About Splitted"), #selector(showAbout))
    private lazy var quitItem = makeItem(String(localized: "Quit Splitted"), #selector(quit), keyEquivalent: "q")

    init(state: AppState, showPermissionGuide: @escaping () -> Void) {
        self.state = state
        self.showPermissionGuide = showPermissionGuide
        super.init()

        menu.autoenablesItems = false
        menu.delegate = self
        permissionItem.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        // 以下功能在后续里程碑实现：编辑布局 M5，设置 M6。
        editLayoutItem.isEnabled = false
        settingsItem.isEnabled = false

        for item in [
            permissionItem, permissionSeparator,
            pauseItem, autoPlaceItem, .separator(),
            editLayoutItem, settingsItem, diagnosticsItem, .separator(),
            aboutItem, quitItem,
        ] {
            menu.addItem(item)
        }
        statusItem.menu = menu
    }

    func refresh() {
        let needsPermission = !state.isAccessibilityTrusted
        permissionItem.isHidden = !needsPermission
        permissionSeparator.isHidden = !needsPermission
        pauseItem.title = state.isPaused ? String(localized: "Resume") : String(localized: "Pause")
        autoPlaceItem.state = state.isAutoPlaceEnabled ? .on : .off

        guard let button = statusItem.button else { return }
        let symbol = needsPermission ? "exclamationmark.triangle" : "rectangle.split.2x2"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Splitted")
        image?.isTemplate = true
        button.image = image
        button.appearsDisabled = state.isPaused
        button.toolTip = needsPermission ? String(localized: "Splitted needs Accessibility access") : "Splitted"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
    }

    private func makeItem(_ title: String, _ action: Selector?, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        return item
    }

    @objc private func permissionItemClicked() {
        showPermissionGuide()
    }

    @objc private func togglePause() {
        state.isPaused.toggle()
        Diagnostics.record("menu.paused", level: .notice, ["paused": state.isPaused])
        refresh()
    }

    @objc private func toggleAutoPlace() {
        state.isAutoPlaceEnabled.toggle()
        Diagnostics.record("menu.autoPlace", level: .notice, ["enabled": state.isAutoPlaceEnabled])
        refresh()
    }

    @objc private func revealDiagnosticLog() {
        let url = Diagnostics.logFileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    @objc private func showAbout() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
