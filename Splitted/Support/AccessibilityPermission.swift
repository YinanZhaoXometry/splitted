import AppKit
import ApplicationServices

/// 检测辅助功能授权。授权和撤销都靠每秒轮询发现，不需要重启应用。
@MainActor
final class AccessibilityPermission {
    private(set) var isTrusted = AXIsProcessTrusted()
    var onChange: ((Bool) -> Void)?
    private var timer: Timer?

    func startMonitoring() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh() {
        let trusted = AXIsProcessTrusted()
        guard trusted != isTrusted else { return }
        isTrusted = trusted
        onChange?(trusted)
    }

    /// 让系统把 Splitted 列进“辅助功能”名单，再直接打开那一页。
    func requestAccess() {
        // kAXTrustedCheckOptionPrompt 是 C 全局变量，Swift 6 严格并发下不能直接引用。
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)

        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        Diagnostics.permissions.info("Requested accessibility access")
    }
}
