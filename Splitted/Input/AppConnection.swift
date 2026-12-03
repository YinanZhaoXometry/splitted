import ApplicationServices
import Foundation
import SplittedCore

/// 连接报告给主线程的事件。`connection` 用来丢弃已被替换的旧连接发来的事件。
struct ConnectionUpdate: Sendable {
    enum Event: Sendable {
        case windowAdded(WindowSnapshot, source: DiscoverySource)
        case windowChanged(CGWindowID, WindowChange)
        case windowRemoved(CGWindowID, reason: RemovalReason)
        /// 对账要找的窗口在辅助功能接口里没找到。
        case unmatched([CGWindowID])
        case accessibilityDisabled
    }

    let connection: AppConnection
    let event: Event
}

enum WindowChange: Sendable {
    case frame(CGRect)
    case minimized(Bool)
    case fullScreen(Bool)
    case classified(isStandard: Bool, subrole: String?)
}

/// 设置一次窗口位置的结果。
enum ApplyResult: Sendable {
    /// expected 是应用接受后窗口应停的边框，actual 是设置完回读到的边框。
    /// setFailures 记录返回了错误的设置步骤；有的应用报错但其实设置成功了，所以以回读结果为准。
    case applied(expected: CGRect, actual: CGRect, isResizable: Bool, setFailures: String?)
    case gone
    case failed(step: String, AXError)
}

enum FrameRead: Sendable {
    case frame(CGRect)
    case gone
    case failed(AXError)
}

enum RemovalReason: String, Sendable {
    case destroyed
    /// 对账发现窗口已从系统窗口列表消失，并经辅助功能接口确认。
    case vanished
}

struct AXObserverBox: @unchecked Sendable {
    let raw: AXObserver
}

/// 一个应用的辅助功能连接：注册监听（含重试）、登记窗口、处理通知。
///
/// 执行器是这个应用独占的串行队列，所以对它的辅助功能调用（同步的跨进程请求）
/// 即使卡住，也只卡住这一个应用，不影响主线程和其他应用（架构 7.6）。
actor AppConnection {
    enum Command: Sendable {
        case notification(String, AXElement, windowID: CGWindowID?)
        case reconcile(missing: [CGWindowID])
        case confirmVanished([CGWindowID])
    }

    private enum RegistrationState {
        case registering, registered, failed
    }

    private struct WindowDetails {
        var role: String?
        var subrole: String?
        var isModal = false
        var isFullScreen = false
        var isMinimized = false
        var frame: CGRect?
        var title: String?
        var hasWindowButtons = false
    }

    /// 必须注册成功的应用级通知。焦点类通知用来补漏，失败不影响注册结果。
    private static let requiredAppNotification = kAXWindowCreatedNotification
    private static let optionalAppNotifications = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification]
    private static let windowNotifications = [
        kAXUIElementDestroyedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
    ]
    private static let fullScreenAttribute = "AXFullScreen"
    private static let enhancedUserInterfaceAttribute = "AXEnhancedUserInterface"
    private static let detailAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXModalAttribute, fullScreenAttribute,
        kAXMinimizedAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXTitleAttribute,
        kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute,
    ]
    /// 子角色一开始可能还是 AXUnknown，过一会儿再看一次。
    private static let reclassifyDelays: [Duration] = [.milliseconds(100), .milliseconds(300), .seconds(1)]
    private static let consecutiveTimeoutLimit = 3
    private static let suspension: Duration = .seconds(10)
    /// 注册放弃后，对账每次最多这么频繁地再试一次。
    private static let fallbackRegistrationInterval: Duration = .seconds(10)
    #if DEBUG
    private static let dropsDiscoveryNotifications =
        ProcessInfo.processInfo.environment["SPLITTED_DROP_DISCOVERY_NOTIFICATIONS"] == "1"
    #endif

    nonisolated let pid: pid_t
    nonisolated let bundleID: String?
    private nonisolated let queue: DispatchSerialQueue
    private nonisolated let inbox: AsyncStream<Command>.Continuation
    private nonisolated let updates: AsyncStream<ConnectionUpdate>.Continuation

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    private let commands: AsyncStream<Command>
    private let app: AXElement
    private let observer: AXObserverBox
    private var state = RegistrationState.registering
    private var lastRegistrationAttempt: ContinuousClock.Instant?
    private var appNotifications: Set<String> = []
    private var windows: [CGWindowID: AXElement] = [:]
    private var pendingFrameRefresh: Set<CGWindowID> = []
    private var isInvalidated = false
    private var consecutiveTimeouts = 0
    private var suspendedUntil: ContinuousClock.Instant?
    private var reportedAPIDisabled = false

    init(
        pid: pid_t,
        bundleID: String?,
        observer: AXObserverBox,
        updates: AsyncStream<ConnectionUpdate>.Continuation
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.observer = observer
        self.updates = updates
        queue = DispatchSerialQueue(label: "io.github.yinanzhaoxometry.splitted.app.\(pid)")
        (commands, inbox) = AsyncStream.makeStream(of: Command.self)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXTimeouts.messaging)
        self.app = AXElement(raw: app)
    }

    nonisolated func start() {
        Task { await self.processCommands() }
        Task { await self.registerWithRetry() }
    }

    /// 事件按到达顺序处理。
    nonisolated func send(_ command: Command) {
        inbox.yield(command)
    }

    nonisolated func invalidate() {
        inbox.finish()
        Task { await self.markInvalidated() }
    }

    private func markInvalidated() {
        isInvalidated = true
        windows.removeAll()
    }

    private func processCommands() async {
        for await command in commands {
            guard !isInvalidated else { return }
            switch command {
            case let .notification(name, element, windowID):
                handle(name, element: element.raw, windowID: windowID)
            case let .reconcile(missing):
                reconcile(missing: missing)
            case let .confirmVanished(ids):
                confirmVanished(ids)
            }
        }
    }

    // MARK: - 注册（架构 7.1）

    private func registerWithRetry() async {
        let started = ContinuousClock.now
        var attempt = 0
        while !isInvalidated {
            attempt += 1
            let failure = attemptRegistration()
            let elapsed = ContinuousClock.now - started
            guard let failure else {
                Diagnostics.record("observer.registered", [
                    "bundle": bundleID, "pid": pid, "attempt": attempt, "elapsedMs": elapsed,
                    "windows": windows.count, "missingNotifications": missingOptionalNotifications,
                ])
                await retryOptionalNotifications(since: started)
                return
            }
            if failure.error == .apiDisabled {
                state = .failed
                reportAPIDisabled()
                return
            }
            guard let delay = ObserverRetryPolicy.delay(afterAttempt: attempt, elapsed: elapsed) else {
                state = .failed
                Diagnostics.record("observer.gaveUp", level: .warning, [
                    "bundle": bundleID, "pid": pid, "attempt": attempt, "elapsedMs": elapsed,
                    "step": failure.step, "axError": failure.error.rawValue,
                ])
                return
            }
            Diagnostics.record("observer.attempt", [
                "bundle": bundleID, "pid": pid, "attempt": attempt, "elapsedMs": elapsed,
                "step": failure.step, "axError": failure.error.rawValue, "retryInMs": delay,
            ])
            try? await Task.sleep(for: delay)
        }
    }

    /// 先注册监听，再枚举窗口（架构 6.1 第 1 点）：这样注册完成前就已创建的窗口也不会漏掉。
    /// 返回 nil 表示成功；失败时返回失败的步骤和错误码。
    private func attemptRegistration() -> (step: String, error: AXError)? {
        lastRegistrationAttempt = .now
        if !appNotifications.contains(Self.requiredAppNotification) {
            let error = addAppNotification(Self.requiredAppNotification)
            guard error == .success else { return (Self.requiredAppNotification, error) }
        }
        for name in Self.optionalAppNotifications where !appNotifications.contains(name) {
            _ = addAppNotification(name)
        }
        let (error, value) = app.raw.copyValue(kAXWindowsAttribute)
        // 没有窗口的应用可能返回 noValue，这不算失败；之后的窗口靠创建通知发现。
        guard error == .success || error == .noValue else { return (kAXWindowsAttribute, error) }
        state = .registered
        for element in AXDecode.elements(value) {
            registerWindow(element, source: .enumeration)
        }
        return nil
    }

    /// 注册成功时焦点类通知可能还没注册上，在同一个 30 秒期限内每秒补一次。
    private func retryOptionalNotifications(since started: ContinuousClock.Instant) async {
        while !isInvalidated, missingOptionalNotifications != nil,
              ContinuousClock.now - started + ObserverRetryPolicy.steadyInterval <= ObserverRetryPolicy.giveUpAfter {
            try? await Task.sleep(for: ObserverRetryPolicy.steadyInterval)
            for name in Self.optionalAppNotifications where !appNotifications.contains(name) {
                if addAppNotification(name) == .success {
                    Diagnostics.record("observer.notificationAdded", ["bundle": bundleID, "pid": pid, "notification": name])
                }
            }
        }
    }

    private func addAppNotification(_ name: String) -> AXError {
        let error = AXObserverAddNotification(observer.raw, app.raw, name as CFString, nil)
        guard error == .success || error == .notificationAlreadyRegistered else { return error }
        appNotifications.insert(name)
        return .success
    }

    private var missingOptionalNotifications: String? {
        let missing = Self.optionalAppNotifications.filter { !appNotifications.contains($0) }
        return missing.isEmpty ? nil : missing.joined(separator: ",")
    }

    // MARK: - 窗口

    /// 登记一个窗口并返回它的编号；不是窗口或者对应不到窗口编号时返回 nil。已登记过的直接返回编号。
    /// wanted 里的窗口是对账要找的，它们的来源记为 `reconciler`。
    @discardableResult
    private func registerWindow(
        _ element: AXUIElement,
        source: DiscoverySource,
        wanted: Set<CGWindowID> = []
    ) -> CGWindowID? {
        var details: WindowDetails?
        let windowID: CGWindowID
        if let id = WindowIdentity.windowID(of: element).1 {
            windowID = id
        } else {
            let read = readDetails(element)
            details = read
            guard read.role == kAXWindowRole else { return nil }
            guard let frame = read.frame,
                  let id = WindowIDMatcher.match(
                      pid: pid, frame: frame, title: read.title,
                      in: WindowList.all(), excluding: Set(windows.keys)
                  ) else {
                Diagnostics.record("window.idUnresolved", level: .warning, [
                    "bundle": bundleID, "pid": pid, "source": source.rawValue, "frame": read.frame,
                ])
                return nil
            }
            windowID = id
        }
        if windows[windowID] != nil { return windowID }

        let read = details ?? readDetails(element)
        guard read.role == kAXWindowRole else { return nil }
        windows[windowID] = AXElement(raw: element)
        let refcon = UnsafeMutableRawPointer(bitPattern: UInt(windowID))
        for name in Self.windowNotifications {
            let error = AXObserverAddNotification(observer.raw, element, name as CFString, refcon)
            if error != .success && error != .notificationAlreadyRegistered {
                Diagnostics.record("window.notificationFailed", level: .warning, [
                    "bundle": bundleID, "pid": pid, "window": windowID, "notification": name, "axError": error.rawValue,
                ])
            }
        }

        let snapshot = makeSnapshot(windowID, element: element, details: read)
        report(.windowAdded(snapshot, source: wanted.contains(windowID) ? .reconciler : source))
        if !snapshot.isStandard {
            scheduleReclassification(windowID)
        }
        return windowID
    }

    private func readDetails(_ element: AXUIElement) -> WindowDetails {
        let (_, values) = measured { element.copyValues(Self.detailAttributes) }
        return WindowDetails(
            role: AXDecode.string(values[0]),
            subrole: AXDecode.string(values[1]),
            isModal: AXDecode.bool(values[2]),
            isFullScreen: AXDecode.bool(values[3]),
            isMinimized: AXDecode.bool(values[4]),
            frame: AXDecode.frame(position: values[5], size: values[6]),
            title: AXDecode.string(values[7]),
            hasWindowButtons: values[8...10].contains { $0 != nil }
        )
    }

    private func makeSnapshot(_ windowID: CGWindowID, element: AXUIElement, details: WindowDetails) -> WindowSnapshot {
        WindowSnapshot(
            windowID: windowID,
            element: AXElement(raw: element),
            subrole: details.subrole,
            isStandard: WindowClassifier.isStandard(
                role: details.role,
                subrole: details.subrole,
                isModal: details.isModal,
                hasWindowButtons: details.hasWindowButtons,
                layer: WindowList.entry(for: windowID)?.layer
            ),
            frame: details.frame,
            isMinimized: details.isMinimized,
            isFullScreen: details.isFullScreen
        )
    }

    private func scheduleReclassification(_ windowID: CGWindowID) {
        Task {
            for delay in Self.reclassifyDelays {
                try? await Task.sleep(for: delay)
                guard !isInvalidated, !isSuspended(), let element = windows[windowID] else { return }
                let snapshot = makeSnapshot(windowID, element: element.raw, details: readDetails(element.raw))
                if snapshot.isStandard {
                    report(.windowChanged(windowID, .classified(isStandard: true, subrole: snapshot.subrole)))
                    return
                }
            }
        }
    }

    private func handle(_ name: String, element: AXUIElement, windowID: CGWindowID?) {
        Diagnostics.record("ax.notification", level: .debug, ["pid": pid, "name": name, "window": windowID])
        if isSuspended() { return }
        #if DEBUG
        // 验收 PRD S3 用：屏蔽发现新窗口的通知，只剩对账能发现新窗口。
        if Self.dropsDiscoveryNotifications, windowID == nil { return }
        #endif
        switch name {
        case kAXWindowCreatedNotification:
            registerWindow(element, source: .notification)
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            registerWindow(element, source: .focus)
        case kAXUIElementDestroyedNotification:
            if let windowID { removeWindow(windowID, reason: .destroyed) }
        case kAXWindowMiniaturizedNotification:
            if let windowID, windows[windowID] != nil { report(.windowChanged(windowID, .minimized(true))) }
        case kAXWindowDeminiaturizedNotification:
            if let windowID, windows[windowID] != nil { report(.windowChanged(windowID, .minimized(false))) }
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            // 拖动时移动通知很密集，同一窗口还没处理的刷新合并成一次。
            guard let windowID, windows[windowID] != nil, pendingFrameRefresh.insert(windowID).inserted else { return }
            let resized = name == kAXWindowResizedNotification
            Task { self.refreshFrame(windowID, includingFullScreen: resized) }
        default:
            break
        }
    }

    private func refreshFrame(_ windowID: CGWindowID, includingFullScreen: Bool) {
        pendingFrameRefresh.remove(windowID)
        guard !isInvalidated, !isSuspended(), let element = windows[windowID] else { return }
        var attributes = [kAXPositionAttribute, kAXSizeAttribute]
        if includingFullScreen { attributes.append(Self.fullScreenAttribute) }
        let (error, values) = measured { element.raw.copyValues(attributes) }
        if error == .invalidUIElement {
            removeWindow(windowID, reason: .destroyed)
            return
        }
        if let frame = AXDecode.frame(position: values[0], size: values[1]) {
            report(.windowChanged(windowID, .frame(frame)))
        }
        if includingFullScreen, error == .success {
            report(.windowChanged(windowID, .fullScreen(AXDecode.bool(values[2]))))
        }
    }

    private func removeWindow(_ windowID: CGWindowID, reason: RemovalReason) {
        guard windows.removeValue(forKey: windowID) != nil else { return }
        pendingFrameRefresh.remove(windowID)
        report(.windowRemoved(windowID, reason: reason))
    }

    // MARK: - 设置窗口位置（架构 6.3）

    /// 按“位置、大小、位置”设置，再按应用实际接受的尺寸算出窗口应停的边框，位置不对就再修正一次。
    /// 不能调整大小的窗口只设位置，居中放进目标区域。
    func apply(_ windowID: CGWindowID, target: CGRect, visibleFrame: CGRect) -> ApplyResult {
        guard !isInvalidated, let window = windows[windowID]?.raw else { return .gone }
        guard !isSuspended() else { return .failed(step: "suspended", .cannotComplete) }
        let (settableError, isResizable) = measured { window.isSettable(kAXSizeAttribute) }
        if settableError == .invalidUIElement {
            removeWindow(windowID, reason: .destroyed)
            return .gone
        }

        // 开着增强界面时，有的应用以动画方式改大小，回读结果不准，设置期间暂时关掉。
        let enhanced = AXDecode.bool(measured { app.raw.copyValue(Self.enhancedUserInterfaceAttribute) }.1)
        if enhanced { _ = set { app.raw.setBool(Self.enhancedUserInterfaceAttribute, false) } }
        defer {
            if enhanced { _ = set { app.raw.setBool(Self.enhancedUserInterfaceAttribute, true) } }
        }

        var failures: [String] = []
        func run(_ step: String, _ call: () -> AXError) -> AXError {
            let error = set(call)
            if error != .success { failures.append("\(step)=\(error.rawValue)") }
            return error
        }

        var expected = target
        if isResizable {
            for (step, call) in [
                ("position", { window.setPosition(target.origin) }),
                ("size", { window.setSize(target.size) }),
                ("position", { window.setPosition(target.origin) }),
            ] as [(String, () -> AXError)] {
                let error = run(step, call)
                if error == .invalidUIElement { return windowGone(windowID) }
                if error == .apiDisabled { return .failed(step: step, error) }
            }
        } else {
            switch readFrame(windowID) {
            case let .frame(current):
                expected = WindowFit.expectedFrame(
                    target: target, appliedSize: current.size, isResizable: false, visibleFrame: visibleFrame
                )
            case .gone: return .gone
            case let .failed(error): return .failed(step: "read", error)
            }
            let error = run("position", { window.setPosition(expected.origin) })
            if error == .invalidUIElement { return windowGone(windowID) }
            if error == .apiDisabled { return .failed(step: "position", error) }
        }

        var actual: CGRect
        switch readFrame(windowID) {
        case let .frame(frame): actual = frame
        case .gone: return .gone
        case let .failed(error): return .failed(step: "read", error)
        }
        if isResizable {
            expected = WindowFit.expectedFrame(
                target: target, appliedSize: actual.size, isResizable: true, visibleFrame: visibleFrame
            )
        }
        if !Self.isApproximatelyAt(actual.origin, expected.origin) {
            _ = run("adjust", { window.setPosition(expected.origin) })
            if case let .frame(frame) = readFrame(windowID) { actual = frame }
        }
        return .applied(
            expected: expected, actual: actual, isResizable: isResizable,
            setFailures: failures.isEmpty ? nil : failures.joined(separator: ",")
        )
    }

    func readFrame(_ windowID: CGWindowID) -> FrameRead {
        guard !isInvalidated, let window = windows[windowID]?.raw else { return .gone }
        guard !isSuspended() else { return .failed(.cannotComplete) }
        let (error, values) = measured { window.copyValues([kAXPositionAttribute, kAXSizeAttribute]) }
        if error == .invalidUIElement {
            removeWindow(windowID, reason: .destroyed)
            return .gone
        }
        guard let frame = AXDecode.frame(position: values[0], size: values[1]) else {
            return .failed(error == .success ? .noValue : error)
        }
        return .frame(frame)
    }

    private func set(_ call: () -> AXError) -> AXError {
        measured { (call(), ()) }.0
    }

    private func windowGone(_ windowID: CGWindowID) -> ApplyResult {
        removeWindow(windowID, reason: .destroyed)
        return .gone
    }

    private static func isApproximatelyAt(_ point: CGPoint, _ other: CGPoint) -> Bool {
        abs(point.x - other.x) <= ZoneEngine.defaultTolerance && abs(point.y - other.y) <= ZoneEngine.defaultTolerance
    }

    // MARK: - 对账（架构 7.3）

    private func reconcile(missing: [CGWindowID]) {
        // 还在注册重试中：注册成功后的枚举会把它们带上。
        guard state != .registering, !isSuspended() else { return }
        if state == .failed {
            retryRegistrationIfDue()
        }
        let (error, value) = measured { app.raw.copyValue(kAXWindowsAttribute) }
        guard error == .success || error == .noValue else {
            Diagnostics.record("reconciler.enumerateFailed", level: .warning, [
                "bundle": bundleID, "pid": pid, "axError": error.rawValue,
            ])
            report(.unmatched(missing))
            return
        }
        let wanted = Set(missing)
        var found = Set<CGWindowID>()
        for element in AXDecode.elements(value) {
            if let id = registerWindow(element, source: .enumeration, wanted: wanted) {
                found.insert(id)
            }
        }
        let unmatched = missing.filter { !found.contains($0) }
        if !unmatched.isEmpty {
            report(.unmatched(unmatched))
        }
    }

    private func retryRegistrationIfDue() {
        if let last = lastRegistrationAttempt, ContinuousClock.now - last < Self.fallbackRegistrationInterval { return }
        if let failure = attemptRegistration() {
            Diagnostics.record("observer.attempt", [
                "bundle": bundleID, "pid": pid, "trigger": "reconciler", "step": failure.step, "axError": failure.error.rawValue,
            ])
        } else {
            Diagnostics.record("observer.registered", [
                "bundle": bundleID, "pid": pid, "trigger": "reconciler", "windows": windows.count,
            ])
        }
    }

    private func confirmVanished(_ ids: [CGWindowID]) {
        for id in ids {
            guard let element = windows[id] else {
                report(.windowRemoved(id, reason: .vanished))
                continue
            }
            if isSuspended() { return }
            let (error, _) = measured { element.raw.copyValue(kAXRoleAttribute) }
            if error == .invalidUIElement {
                removeWindow(id, reason: .vanished)
            }
        }
    }

    // MARK: - 隔离无响应的应用（架构 7.6）

    /// 执行一次辅助功能调用并记录结果：连续超时 3 次暂停这个应用 10 秒；
    /// 返回 `apiDisabled` 说明授权被撤销。注册阶段的超时不计数，避免启动慢的应用被暂停而错过首个窗口。
    private func measured<T>(_ call: () -> (AXError, T)) -> (AXError, T) {
        let started = ContinuousClock.now
        let result = call()
        let elapsed = ContinuousClock.now - started
        switch result.0 {
        case .apiDisabled:
            reportAPIDisabled()
        case .cannotComplete where elapsed >= AXTimeouts.timeoutThreshold && state == .registered:
            consecutiveTimeouts += 1
            Diagnostics.record("ax.timeout", level: .warning, [
                "bundle": bundleID, "pid": pid, "consecutive": consecutiveTimeouts, "elapsedMs": elapsed,
            ])
            if consecutiveTimeouts >= Self.consecutiveTimeoutLimit {
                consecutiveTimeouts = 0
                suspendedUntil = .now + Self.suspension
                Diagnostics.record("ax.suspended", level: .warning, [
                    "bundle": bundleID, "pid": pid, "durationMs": Self.suspension,
                ])
            }
        default:
            consecutiveTimeouts = 0
        }
        return result
    }

    private func isSuspended() -> Bool {
        guard let until = suspendedUntil else { return false }
        if ContinuousClock.now < until { return true }
        suspendedUntil = nil
        Diagnostics.record("ax.resumed", ["bundle": bundleID, "pid": pid])
        return false
    }

    private func reportAPIDisabled() {
        guard !reportedAPIDisabled else { return }
        reportedAPIDisabled = true
        report(.accessibilityDisabled)
    }

    private func report(_ event: ConnectionUpdate.Event) {
        updates.yield(ConnectionUpdate(connection: self, event: event))
    }
}
