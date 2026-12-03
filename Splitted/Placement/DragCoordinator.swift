import AppKit
import SplittedCore

/// 拖动吸附和 Option 跨区（PRD 4.2、4.3）：把 `EventTap` 的事件和被按下窗口的边框采样交给 `DragSession`，
/// 按它的结果显示分区面板，松手后用 `WindowMover` 吸附。
///
/// 按下鼠标时只查系统窗口列表，不向目标应用发辅助功能请求（架构 6.2 第 1 点）。
@MainActor
final class DragCoordinator {
    /// 判断是在移动还是改大小时，读窗口边框的最短间隔（架构 6.2 第 2 点）。
    static let sampleInterval: Duration = .milliseconds(16)
    /// 松手时窗口还没登记（应用刚启动、注册还在重试），最多等这么久。
    static let registrationWait: Duration = .seconds(1)

    /// 没有暂停。
    var isEnabled: () -> Bool = { true }

    private let registry: WindowRegistry
    private let hub: AXObserverHub
    private let mover: WindowMover
    private let layouts: LayoutStore
    private let mouse: MouseActivity
    /// 布局文件被改过就重读，并核对吸附记录。
    private let refreshLayouts: () -> Void
    private let tap = EventTap()
    private let overlay = ZoneOverlay()
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    private var session = DragSession()
    /// 被按下窗口所属的进程。
    private var pid: pid_t = 0
    private var lastSample: ContinuousClock.Instant?

    init(
        registry: WindowRegistry,
        hub: AXObserverHub,
        mover: WindowMover,
        layouts: LayoutStore,
        mouse: MouseActivity,
        refreshLayouts: @escaping () -> Void
    ) {
        self.registry = registry
        self.hub = hub
        self.mover = mover
        self.layouts = layouts
        self.mouse = mouse
        self.refreshLayouts = refreshLayouts
        tap.onEvent = { [weak self] event in self?.handle(event) }
    }

    func start() {
        tap.start()
    }

    func stop() {
        step(nil) { $0.cancel() }
        tap.stop()
        mouse.reset()
    }

    #if DEBUG
    func debugDisableEventTap(invalidate: Bool) {
        tap.debugDisable(invalidate: invalidate)
    }
    #endif

    private func handle(_ event: TapEvent) {
        switch event {
        case let .mouse(mouse):
            switch mouse.kind {
            case .down: mouseDown(mouse)
            case .dragged: mouseDragged(mouse)
            case .up: mouseUp(mouse)
            }
        case let .optionChanged(down):
            step(nil) { $0.optionChanged(down) }
        case .escape:
            step(nil) { $0.escape() }
        case let .disabledBySystem(reason):
            Diagnostics.record("eventTap.reenabled", level: .warning, ["trigger": reason])
            // 停用期间可能漏了松开事件。
            if session.phase != .idle, !mouse.isButtonDown {
                step(nil) { $0.cancel() }
            }
        }
    }

    private func mouseDown(_ event: MouseEvent) {
        mouse.record(event.location, at: event.received)
        // 上一次拖动没收到松开事件。
        step(nil) { $0.cancel() }
        guard isEnabled(),
              let entry = DragTargeting.windowUnder(event.location, in: WindowList.onScreen(), excludingPID: ownPID) else { return }
        func ignored(_ reason: String) {
            Diagnostics.record("drag.ignored", level: .debug, ["pid": entry.pid, "window": entry.windowID, "reason": reason])
        }
        guard hub.connection(for: entry.pid) != nil else { return ignored("untracked") }
        // 还没登记的窗口照样跟着，松手时再确认（应用刚启动时注册可能还在重试）。
        if let window = registry[entry.windowID], !window.isManageable { return ignored("notManageable") }
        refreshLayouts()
        let displays = dragDisplays()
        guard !displays.isEmpty else { return ignored("noLayout") }
        Diagnostics.record("drag.pressed", level: .debug, [
            "pid": entry.pid, "window": entry.windowID, "frame": entry.frame, "point": event.location,
        ])
        pid = entry.pid
        lastSample = nil
        _ = session.press(
            windowID: entry.windowID, frame: entry.frame, at: event.location,
            optionDown: event.isOptionDown, displays: displays
        )
    }

    private func mouseDragged(_ event: MouseEvent) {
        guard session.phase != .idle else { return }
        step(event) { $0.pointerMoved(to: event.location, optionDown: event.isOptionDown) }
        if session.phase == .pressed {
            sampleFrame(event, force: false)
        }
    }

    private func mouseUp(_ event: MouseEvent) {
        guard session.phase != .idle else { return }
        // 最后一次采样之后窗口可能才开始动。
        if session.phase == .pressed {
            sampleFrame(event, force: true)
        }
        step(event) { $0.release(at: event.location, optionDown: event.isOptionDown) }
    }

    private func sampleFrame(_ event: MouseEvent, force: Bool) {
        let now = ContinuousClock.now
        if !force, let lastSample, now - lastSample < Self.sampleInterval { return }
        lastSample = now
        guard let id = session.windowID else { return }
        guard let frame = WindowList.entry(for: id)?.frame else {
            step(event) { $0.cancel() }
            return
        }
        step(event) { $0.windowFrameChanged(frame) }
    }

    /// 执行一步状态机，并按结果更新分区面板、Esc 拦截和吸附。
    private func step(_ event: MouseEvent?, _ change: (inout DragSession) -> DragSession.Effect) {
        let windowID = session.windowID
        let wasActive = session.isActive
        let effect = change(&session)
        switch effect {
        case .none:
            break
        case .began:
            tap.interceptsEscape = true
            overlay.show(displays: session.displays, target: session.target)
            Diagnostics.record("drag.began", [
                "bundle": hub.connection(for: pid)?.bundleID, "pid": pid, "window": windowID,
                "latencyMs": event.map { ContinuousClock.now - $0.received },
            ])
        case .targetChanged:
            overlay.update(target: session.target)
        case let .ended(ending):
            tap.interceptsEscape = false
            overlay.hide()
            guard wasActive, let windowID else { return }
            finish(ending, windowID: windowID, pid: pid)
        }
    }

    private func finish(_ ending: DragSession.Ending, windowID: CGWindowID, pid: pid_t) {
        let bundleID = hub.connection(for: pid)?.bundleID
        switch ending {
        case let .snap(target):
            Diagnostics.record("drag.released", [
                "bundle": bundleID, "pid": pid, "window": windowID, "outcome": "snap",
                "zones": target.zones.map { String($0.priority) }.joined(separator: ","),
                "span": target.isSpan ? true : nil, "target": target.frame, "display": target.displayKey,
            ])
            Task { await snap(windowID, pid: pid, to: target) }
        case .dropped, .cancelled:
            Diagnostics.record("drag.released", [
                "bundle": bundleID, "pid": pid, "window": windowID, "outcome": ending == .dropped ? "dropped" : "cancelled",
            ])
        case .resized, .released:
            break
        }
    }

    private func snap(_ windowID: CGWindowID, pid: pid_t, to target: DragTarget) async {
        // 等窗口服务器完成这次移动，否则会被系统的拖动收尾覆盖（架构 6.2 第 5 点）。
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        guard isEnabled() else { return skipped(windowID, pid: pid, reason: "disabled") }
        guard let connection = hub.connection(for: pid) else { return skipped(windowID, pid: pid, reason: "untracked") }
        if registry[windowID] == nil {
            connection.send(.reconcile(missing: [windowID]))
            let deadline = ContinuousClock.now + Self.registrationWait
            while registry[windowID] == nil, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        guard let window = registry[windowID] else { return skipped(windowID, pid: pid, reason: "unregistered") }
        guard window.isManageable else { return skipped(windowID, pid: pid, reason: "notManageable") }
        await mover.snap(WindowMover.Request(
            windowID: windowID, connection: connection, displayKey: target.displayKey,
            visibleFrame: target.visibleFrame, zoneIDs: Set(target.zones.map(\.id)), zoneFrame: target.frame,
            reason: "drag"
        ))
    }

    private func skipped(_ windowID: CGWindowID, pid: pid_t, reason: String) {
        Diagnostics.record("drag.skipped", level: .warning, [
            "bundle": hub.connection(for: pid)?.bundleID, "pid": pid, "window": windowID, "reason": reason,
        ])
    }

    private func dragDisplays() -> [DragDisplay] {
        DisplayCatalog.current().compactMap { geometry in
            guard let zones = layouts.layouts.layout(forDisplayKey: geometry.key)?.zones, !zones.isEmpty else { return nil }
            return DragDisplay(geometry: geometry, zones: zones)
        }
    }
}
