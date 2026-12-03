import AppKit
import SplittedCore

/// 当前连接的显示器，换算成全局坐标（左上角原点、以主显示器为基准）。
/// 应用里只有这里把 `NSScreen` 的 AppKit 坐标换成全局坐标。
@MainActor
enum DisplayCatalog {
    static func current() -> [DisplayGeometry] {
        let screens = NSScreen.screens
        // screens 的第一项是带菜单栏的主显示器，全局坐标以它为基准。
        guard let primaryHeight = screens.first?.frame.height else { return [] }
        return screens.map { screen in
            DisplayGeometry(
                key: DisplayKey.make(uuid: uuid(of: screen), size: screen.frame.size),
                frame: ScreenCoordinates.flip(screen.frame, primaryDisplayHeight: primaryHeight),
                visibleFrame: ScreenCoordinates.flip(screen.visibleFrame, primaryDisplayHeight: primaryHeight)
            )
        }
    }

    /// 全局坐标换成 AppKit 坐标，用来摆放 Splitted 自己的窗口（分区面板）。
    static func appKitFrame(fromGlobal rect: CGRect) -> CGRect {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return rect }
        return ScreenCoordinates.flip(rect, primaryDisplayHeight: primaryHeight)
    }

    private static func uuid(of screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }
}
