import ApplicationServices
import Foundation
import SplittedCore

/// 让 AX 元素可以在应用的串行队列和主线程之间传递。辅助功能接口本身可以在任何线程调用。
struct AXElement: @unchecked Sendable {
    let raw: AXUIElement
}

/// 架构 7.6：所有辅助功能请求的消息超时。
enum AXTimeouts {
    static let messaging: Float = 0.5
    /// 调用耗时达到这个值并返回 `cannotComplete`，算作一次超时。
    static let timeoutThreshold: Duration = .milliseconds(450)
}

/// 架构 8.1：AX 窗口元素到窗口编号的对应。私有函数通过 `dlsym` 查找，找不到时由调用方退回到窗口列表匹配。
enum WindowIdentity {
    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    private static let getWindow: GetWindow? = {
        // RTLD_DEFAULT：在已加载的所有镜像里查找。
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: GetWindow.self)
    }()

    static var isPrivateAPIAvailable: Bool { getWindow != nil }

    static func windowID(of element: AXUIElement) -> (AXError, CGWindowID?) {
        guard let getWindow else { return (.notImplemented, nil) }
        var id: CGWindowID = 0
        let error = getWindow(element, &id)
        return (error, error == .success && id != 0 ? id : nil)
    }
}

extension AXUIElement {
    /// 一次跨进程请求读取多个属性。某个属性读不到时，对应位置为 nil。
    func copyValues(_ attributes: [String]) -> (AXError, [CFTypeRef?]) {
        var values: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(self, attributes as CFArray, AXCopyMultipleAttributeOptions(), &values)
        guard error == .success, let array = values as [AnyObject]? else {
            return (error, Array(repeating: nil, count: attributes.count))
        }
        let decoded: [CFTypeRef?] = array.map { value in
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { return nil }
            return value
        }
        return (.success, decoded)
    }

    func copyValue(_ attribute: String) -> (AXError, CFTypeRef?) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(self, attribute as CFString, &value)
        return (error, value)
    }

    func isSettable(_ attribute: String) -> (AXError, Bool) {
        var settable: DarwinBoolean = false
        let error = AXUIElementIsAttributeSettable(self, attribute as CFString, &settable)
        return (error, error == .success && settable.boolValue)
    }

    func setPosition(_ point: CGPoint) -> AXError {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return .illegalArgument }
        return AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, value)
    }

    func setSize(_ size: CGSize) -> AXError {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return .illegalArgument }
        return AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, value)
    }

    func setBool(_ attribute: String, _ value: Bool) -> AXError {
        AXUIElementSetAttributeValue(self, attribute as CFString, value as CFBoolean)
    }
}

enum AXDecode {
    static func string(_ value: CFTypeRef?) -> String? {
        value as? String
    }

    static func bool(_ value: CFTypeRef?) -> Bool {
        (value as? Bool) ?? false
    }

    static func elements(_ value: CFTypeRef?) -> [AXUIElement] {
        guard let value, CFGetTypeID(value) == CFArrayGetTypeID() else { return [] }
        return (value as! [AnyObject]).compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? (item as! AXUIElement) : nil
        }
    }

    static func frame(position: CFTypeRef?, size: CFTypeRef?) -> CGRect? {
        guard let position, let size,
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }
}

/// 系统窗口列表。由窗口服务器直接返回，不经过目标应用，所以可以在主线程上调用。
enum WindowList {
    /// 所有桌面上的窗口，包括最小化和隐藏的。
    static func all() -> [WindowListEntry] {
        entries(CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID))
    }

    /// 当前桌面上可见的窗口，按从前到后的顺序。
    static func onScreen() -> [WindowListEntry] {
        entries(CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID))
    }

    static func entry(for windowID: CGWindowID) -> WindowListEntry? {
        entries(CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID)).first
    }

    private static func entries(_ info: CFArray?) -> [WindowListEntry] {
        guard let list = info as? [[String: Any]] else { return [] }
        return list.compactMap(entry)
    }

    private static func entry(_ info: [String: Any]) -> WindowListEntry? {
        guard let number = info[kCGWindowNumber as String] as? Int,
              let pid = info[kCGWindowOwnerPID as String] as? Int,
              let layer = info[kCGWindowLayer as String] as? Int,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
        return WindowListEntry(
            windowID: CGWindowID(number),
            pid: pid_t(pid),
            layer: layer,
            frame: frame,
            isOnScreen: info[kCGWindowIsOnscreen as String] as? Bool ?? false,
            alpha: info[kCGWindowAlpha as String] as? Double ?? 1,
            title: info[kCGWindowName as String] as? String
        )
    }
}
