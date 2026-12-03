import AppKit
import CoreGraphics
import Synchronization

/// 鼠标左键事件，坐标是全局坐标。
struct MouseEvent: Sendable {
    enum Kind: Sendable {
        case down, dragged, up
    }

    let kind: Kind
    let location: CGPoint
    /// 修饰键标志直接从鼠标事件里读（架构 6.2 第 3 点）。
    let isOptionDown: Bool
    /// 监听线程收到事件的时刻，用来测量从事件到显示分区面板的延迟。
    let received: ContinuousClock.Instant
}

enum TapEvent: Sendable {
    case mouse(MouseEvent)
    case optionChanged(Bool)
    /// 拦截下来的 Esc。
    case escape
    /// 系统停用了监听，回调里已经重新启用。
    case disabledBySystem(reason: String)
}

/// 全局事件监听（架构 7.4）：跑在独立线程上，回调里只做最少的工作，事件按到达顺序转到主线程。
/// 只在移动窗口时拦截 Esc，其余事件一律原样放行。每秒检查一次监听是否仍启用，失效了就重建。
@MainActor
final class EventTap {
    static let watchdogInterval: TimeInterval = 1

    var onEvent: ((TapEvent) -> Void)?
    /// 移动窗口时为 true，回调据此拦截 Esc。
    var interceptsEscape: Bool {
        get { context.interceptsEscape.load(ordering: .relaxed) }
        set { context.interceptsEscape.store(newValue, ordering: .relaxed) }
    }

    private let context: TapContext
    private var tap: TapThread?
    private var watchdog: Timer?
    private var hasReportedCreateFailure = false

    init() {
        let relay = Relay()
        context = TapContext { event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { relay.tap?.onEvent?(event) }
            }
        }
        relay.tap = self
    }

    func start() {
        guard watchdog == nil else { return }
        if create() {
            Diagnostics.record("eventTap.started")
        }
        let timer = Timer(timeInterval: Self.watchdogInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHealth() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    func stop() {
        watchdog?.invalidate()
        watchdog = nil
        interceptsEscape = false
        tap?.stop()
        tap = nil
        Diagnostics.record("eventTap.stopped")
    }

    #if DEBUG
    /// PRD S4 验收。停用监听时系统会给回调发停用事件，由回调立即恢复；
    /// invalidate 为 true 时让监听对象失效，回调收不到任何事件，要靠看门狗在 1 秒内重建。
    func debugDisable(invalidate: Bool) {
        guard let tap else { return }
        if invalidate {
            CFMachPortInvalidate(tap.port.raw)
        } else {
            CGEvent.tapEnable(tap: tap.port.raw, enable: false)
        }
        Diagnostics.record("eventTap.debugDisabled", level: .notice, ["invalidate": invalidate])
    }
    #endif

    private func create() -> Bool {
        let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged, .keyDown, .keyUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(context).toOpaque()
        ) else {
            if !hasReportedCreateFailure {
                hasReportedCreateFailure = true
                Diagnostics.record("eventTap.createFailed", level: .error)
            }
            return false
        }
        hasReportedCreateFailure = false
        let thread = TapThread(port: MachPort(raw: port))
        context.port.withLock { $0 = thread.port }
        thread.start()
        tap = thread
        return true
    }

    /// 看门狗：监听被停用就重新启用，监听对象失效或一直没建成就重建。
    private func checkHealth() {
        guard let tap else {
            if create() { Diagnostics.record("eventTap.started", ["trigger": "watchdog"]) }
            return
        }
        if !CFMachPortIsValid(tap.port.raw) {
            tap.stop()
            self.tap = nil
            if create() { Diagnostics.record("eventTap.rebuilt", level: .warning) }
        } else if !CGEvent.tapIsEnabled(tap: tap.port.raw) {
            CGEvent.tapEnable(tap: tap.port.raw, enable: true)
            Diagnostics.record("eventTap.reenabled", level: .warning, ["trigger": "watchdog"])
        }
    }
}

/// 让 `TapContext` 的转发闭包在 `EventTap` 初始化完成前就能建好。
@MainActor
private final class Relay: Sendable {
    weak var tap: EventTap?
}

struct MachPort: @unchecked Sendable {
    let raw: CFMachPort
}

/// 回调用到的状态。监听线程上读，主线程上写。
private final class TapContext: Sendable {
    static let escapeKeyCode: Int64 = 53

    let interceptsEscape = Atomic<Bool>(false)
    /// 拦截了 Esc 的按下，对应的自动重复和松开也要拦截，只在监听线程上读写。
    let isHoldingInterceptedEscape = Atomic<Bool>(false)
    let port = Mutex<MachPort?>(nil)
    let deliver: @Sendable (TapEvent) -> Void

    init(deliver: @escaping @Sendable (TapEvent) -> Void) {
        self.deliver = deliver
    }

    /// 返回 true 表示拦截这个事件。
    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port = port.withLock({ $0 }) {
                CGEvent.tapEnable(tap: port.raw, enable: true)
            }
            deliver(.disabledBySystem(reason: type == .tapDisabledByTimeout ? "timeout" : "userInput"))
        case .leftMouseDown:
            deliver(.mouse(mouseEvent(.down, event)))
        case .leftMouseDragged:
            deliver(.mouse(mouseEvent(.dragged, event)))
        case .leftMouseUp:
            deliver(.mouse(mouseEvent(.up, event)))
        case .flagsChanged:
            deliver(.optionChanged(event.flags.contains(.maskAlternate)))
        case .keyDown where isEscape(event):
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if isRepeat, isHoldingInterceptedEscape.load(ordering: .relaxed) { return true }
            guard interceptsEscape.load(ordering: .relaxed) else { return false }
            isHoldingInterceptedEscape.store(true, ordering: .relaxed)
            deliver(.escape)
            return true
        case .keyUp where isEscape(event):
            return isHoldingInterceptedEscape.exchange(false, ordering: .relaxed)
        default:
            break
        }
        return false
    }

    private func isEscape(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.keyboardEventKeycode) == Self.escapeKeyCode
    }

    private func mouseEvent(_ kind: MouseEvent.Kind, _ event: CGEvent) -> MouseEvent {
        MouseEvent(kind: kind, location: event.location, isOptionDown: event.flags.contains(.maskAlternate), received: .now)
    }
}

private func eventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let context = Unmanaged<TapContext>.fromOpaque(userInfo).takeUnretainedValue()
    return context.handle(type, event) ? nil : Unmanaged.passUnretained(event)
}

/// 运行一个监听的线程。监听失效（`stop` 或系统让它失效）后运行循环没有输入源，线程随之结束。
private final class TapThread: Sendable {
    let port: MachPort
    private let runLoop = Mutex<RunLoopBox?>(nil)

    private struct RunLoopBox: @unchecked Sendable {
        let raw: CFRunLoop
    }

    init(port: MachPort) {
        self.port = port
    }

    func start() {
        let thread = Thread { [self] in
            let source = CFMachPortCreateRunLoopSource(nil, port.raw, 0)
            let current = CFRunLoopGetCurrent()!
            runLoop.withLock { $0 = RunLoopBox(raw: current) }
            CFRunLoopAddSource(current, source, .commonModes)
            CGEvent.tapEnable(tap: port.raw, enable: true)
            CFRunLoopRun()
        }
        thread.name = "io.github.yinanzhaoxometry.splitted.eventTap"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        CFMachPortInvalidate(port.raw)
        if let runLoop = runLoop.withLock({ $0 }) {
            CFRunLoopStop(runLoop.raw)
        }
    }
}
