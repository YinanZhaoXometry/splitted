import Foundation

@MainActor
final class AppState {
    var isAccessibilityTrusted = false
    var isPaused = false
    var isAutoPlaceEnabled = true

    /// 拖动吸附和自动归位只在这个条件下工作。
    var isWindowManagementActive: Bool {
        isAccessibilityTrusted && !isPaused
    }
}
