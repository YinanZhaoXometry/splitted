import CoreGraphics
import Foundation
import SplittedCore

/// 新窗口按优先级自动归位（PRD 4.4），以及 Splitted 启动时登记已经吸附好的窗口（PRD 4.5）。
///
/// 全局只有一个归位队列（架构 6.1 第 5 点）：同时出现的多个新窗口按出现顺序逐个分配，
/// 每分配一个就重新计算占用，避免几个窗口抢到同一个分区。
@MainActor
final class AutoPlacer {
    /// 没有暂停、自动归位开着。
    var isEnabled: () -> Bool = { true }

    private let registry: WindowRegistry
    private let hub: AXObserverHub
    private let mover: WindowMover
    private let layouts: LayoutStore
    private let mouse: MouseActivity
    private var queue: [CGWindowID] = []
    private var queued: Set<CGWindowID> = []
    /// 已经做过归位决定的新窗口。每个新窗口只决定一次。
    private var decided: Set<CGWindowID> = []
    private var worker: Task<Void, Never>?

    init(registry: WindowRegistry, hub: AXObserverHub, mover: WindowMover, layouts: LayoutStore, mouse: MouseActivity) {
        self.registry = registry
        self.hub = hub
        self.mover = mover
        self.layouts = layouts
        self.mouse = mouse
    }

    /// 窗口登记后，或者被重新判定为标准窗口后调用。
    func windowAppeared(_ id: CGWindowID) {
        guard let window = registry[id] else { return }
        if window.isNew {
            enqueue(id)
        } else {
            adoptIfSnapped(id)
        }
    }

    func windowRemoved(_ id: CGWindowID) {
        decided.remove(id)
        mover.cancel(id)
    }

    func reset() {
        worker?.cancel()
        worker = nil
        queue.removeAll()
        queued.removeAll()
        decided.removeAll()
        mover.cancelAll()
    }

    /// 布局文件被改过，或者显示器、Dock、分辨率变了（架构 4.3）：对不上的吸附记录标为未吸附，
    /// 再把正好停在新分区里的窗口登记为吸附。
    func revalidate(reason: String) {
        let displays = DisplayCatalog.current()
        var invalidated = 0
        for window in registry.windows.values {
            guard case let .snapped(displayKey, zoneIDs, zoneFrame, _) = window.snap else { continue }
            if !AutoPlacement.isSnapStillValid(
                zoneIDs: zoneIDs, zoneFrame: zoneFrame, displayKey: displayKey, displays: displays, layouts: layouts.layouts
            ) {
                registry.update(window.windowID) { $0.snap = .unsnapped }
                invalidated += 1
            }
        }
        var adopted = 0
        for id in registry.windowIDs where adoptIfSnapped(id, displays: displays, log: false) {
            adopted += 1
        }
        Diagnostics.record("snap.revalidated", [
            "reason": reason, "invalidated": invalidated, "adopted": adopted,
            "displays": displays.map { "\($0.key) visible=\(DiagnosticLine.describe($0.visibleFrame))" }.joined(separator: "; "),
        ])
    }

    /// 布局文件被改过就重新读，并重新核对吸附记录。
    func reloadLayoutsIfChanged() {
        if layouts.reloadIfChanged() {
            revalidate(reason: "layouts")
        }
    }

    // MARK: - 启动时已吸附的窗口（PRD 4.5）

    @discardableResult
    private func adoptIfSnapped(_ id: CGWindowID, displays: [DisplayGeometry]? = nil, log: Bool = true) -> Bool {
        if displays == nil { reloadLayoutsIfChanged() }
        guard let window = registry[id], window.snap == .unsnapped, window.isManageable,
              let frame = window.frame else { return false }
        guard let adopted = AutoPlacement.adoption(
            of: frame, displays: displays ?? DisplayCatalog.current(), layouts: layouts.layouts
        ) else { return false }
        registry.update(id) {
            $0.snap = .snapped(
                displayKey: adopted.displayKey, zoneIDs: Set(adopted.span.zones.map(\.id)),
                zoneFrame: adopted.span.frame, targetFrame: adopted.span.frame
            )
        }
        if log {
            Diagnostics.record("snap.adopted", [
                "bundle": window.bundleID, "pid": window.pid, "window": id,
                "zones": adopted.span.zones.map { String($0.priority) }.joined(separator: ","),
                "frame": frame, "display": adopted.displayKey,
            ])
        }
        return true
    }

    // MARK: - 新窗口（PRD 4.4）

    private func enqueue(_ id: CGWindowID) {
        guard !decided.contains(id), queued.insert(id).inserted else { return }
        queue.append(id)
        guard worker == nil else { return }
        worker = Task { [weak self] in
            await self?.drain()
        }
    }

    private func drain() async {
        while !Task.isCancelled, !queue.isEmpty {
            let id = queue.removeFirst()
            queued.remove(id)
            await place(id)
        }
        if !Task.isCancelled { worker = nil }
    }

    private func place(_ id: CGWindowID) async {
        guard let window = registry[id], let connection = hub.connection(for: window.pid) else { return }
        reloadLayoutsIfChanged()
        // 用窗口服务器的边框，它比辅助功能通知更新得及时。
        let frame = WindowList.entry(for: id)?.frame ?? window.frame
        let decision: PlacementDecision
        if !isEnabled() {
            decision = .skip(.disabled)
        } else if let frame, mouse.isButtonDown, mouse.pressed(inAnyOf: [frame], since: window.firstSeen) {
            decision = .skip(.userMoving)
        } else {
            decision = AutoPlacement.decide(
                PlacementCandidate(
                    isStandard: window.isStandard,
                    isFullScreen: window.isFullScreen,
                    isMinimized: window.isMinimized,
                    isAppHidden: registry.hiddenPIDs.contains(window.pid),
                    frame: frame
                ),
                displays: DisplayCatalog.current(),
                layouts: layouts.layouts,
                snappedWindows: visibleSnappedWindows()
            )
        }

        let waitedMs = ContinuousClock.now - window.firstSeen
        switch decision {
        case let .skip(reason):
            // 子角色可能还没就绪，之后被重新判定为标准窗口时再决定一次。
            if reason != .notStandard { decided.insert(id) }
            Diagnostics.record("autoPlace.skipped", [
                "bundle": window.bundleID, "pid": window.pid, "window": id, "reason": reason.rawValue,
                "subrole": reason == .notStandard ? window.subrole : nil, "frame": frame, "waitedMs": waitedMs,
            ])
        case let .place(target):
            decided.insert(id)
            Diagnostics.record("autoPlace.target", [
                "bundle": window.bundleID, "pid": window.pid, "window": id, "zone": target.zone.priority,
                "stacked": target.isStacked ? true : nil, "display": target.displayKey, "frame": frame,
                "waitedMs": waitedMs,
            ])
            await mover.snap(WindowMover.Request(
                windowID: id, connection: connection, displayKey: target.displayKey,
                visibleFrame: target.visibleFrame, zoneIDs: [target.zone.id], zoneFrame: target.frame,
                reason: "autoPlace"
            ))
        }
    }

    /// 当前桌面上可见的吸附窗口（PRD 4.5）：没有最小化、没有隐藏、没有全屏，并且在当前桌面上。
    /// 窗口列表只用来判断是否在当前桌面上：刚设置完位置的几毫秒里，它报告的还是旧边框。
    /// 实际边框用登记表里的，它来自辅助功能接口的回读。
    private func visibleSnappedWindows() -> [SnappedWindow] {
        let onScreen = Set(WindowList.all().filter(\.isOnScreen).map(\.windowID))
        return registry.windows.values.compactMap { window in
            guard case let .snapped(_, zoneIDs, _, targetFrame) = window.snap,
                  !window.isMinimized, !window.isFullScreen, !registry.hiddenPIDs.contains(window.pid),
                  onScreen.contains(window.windowID), let actual = window.frame else { return nil }
            return SnappedWindow(zoneIDs: zoneIDs, targetFrame: targetFrame, actualFrame: actual)
        }
    }
}
