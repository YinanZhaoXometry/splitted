import CoreGraphics
import Foundation
import SplittedCore

/// 把窗口设成目标位置和大小、登记为吸附，并在之后的校验期里确认结果（架构 6.3、7.2）。
/// 辅助功能调用都交给窗口所属应用的 `AppConnection`，这里只在主线程上安排和记账。
@MainActor
final class WindowMover {
    struct Request {
        let windowID: CGWindowID
        let connection: AppConnection
        let displayKey: String
        let visibleFrame: CGRect
        let zoneIDs: Set<Zone.ID>
        /// 分区或跨区目标区域的全局坐标。
        let zoneFrame: CGRect
        /// 写进日志：autoPlace 或 drag。
        let reason: String
    }

    private let registry: WindowRegistry
    private let mouse: MouseActivity
    private var verifications: [CGWindowID: Task<Void, Never>] = [:]

    init(registry: WindowRegistry, mouse: MouseActivity) {
        self.registry = registry
        self.mouse = mouse
    }

    /// 设置一次位置，成功后登记为吸附并返回 true。校验期在后台继续，不阻塞调用方。
    @discardableResult
    func snap(_ request: Request) async -> Bool {
        cancel(request.windowID)
        let started = ContinuousClock.now
        let result = await request.connection.apply(
            request.windowID, target: request.zoneFrame, visibleFrame: request.visibleFrame
        )
        guard case let .applied(expected, actual, isResizable, setFailures) = result else {
            failed(request, result: result, attempt: 0)
            return false
        }
        guard registry[request.windowID] != nil else { return false }
        markSnapped(request, targetFrame: expected, actual: actual)
        Diagnostics.record("snap.applied", [
            "bundle": request.connection.bundleID, "pid": request.connection.pid, "window": request.windowID,
            "reason": request.reason, "target": request.zoneFrame,
            "expected": expected == request.zoneFrame ? nil : expected, "actual": actual,
            "resizable": isResizable ? nil : false, "setFailures": setFailures,
            "elapsedMs": ContinuousClock.now - started,
        ])
        verifications[request.windowID] = Task { [weak self] in
            await self?.verify(request, expected: expected, started: started)
        }
        return true
    }

    func cancel(_ windowID: CGWindowID) {
        verifications.removeValue(forKey: windowID)?.cancel()
    }

    func cancelAll() {
        for task in verifications.values { task.cancel() }
        verifications.removeAll()
    }

    // MARK: - 校验期（架构 7.2）

    private func verify(_ request: Request, expected: CGRect, started: ContinuousClock.Instant) async {
        defer { finishVerification(request.windowID) }
        var verifier = SnapVerifier(expected: expected)
        var lastApplied = started
        var delay = SnapVerifier.firstDelay
        while true {
            try? await Task.sleep(for: delay)
            if Task.isCancelled { return }
            let read = await request.connection.readFrame(request.windowID)
            if Task.isCancelled { return }
            let elapsed = ContinuousClock.now - started
            var action: SnapVerifier.Action
            var actual: CGRect?
            switch read {
            case let .frame(frame):
                actual = frame
                registry.update(request.windowID) { $0.frame = frame }
                let touched = mouse.pressed(inAnyOf: [verifier.expected, frame], since: lastApplied)
                action = verifier.check(actual: frame, elapsed: elapsed, userInteracted: touched)
            case .gone:
                action = verifier.check(actual: nil, elapsed: elapsed, userInteracted: false)
            case .failed:
                action = verifier.skipped(elapsed: elapsed)
            }

            if action == .reapply {
                Diagnostics.record("snap.reapplied", level: .notice, [
                    "bundle": request.connection.bundleID, "pid": request.connection.pid, "window": request.windowID,
                    "attempt": verifier.reapplies + 1, "elapsedMs": elapsed,
                    "expected": verifier.expected, "actual": actual,
                ])
                let result = await request.connection.apply(
                    request.windowID, target: request.zoneFrame, visibleFrame: request.visibleFrame
                )
                if Task.isCancelled { return }
                guard case let .applied(newExpected, newActual, _, _) = result else {
                    failed(request, result: result, attempt: verifier.reapplies + 1)
                    return
                }
                lastApplied = .now
                markSnapped(request, targetFrame: newExpected, actual: newActual)
                action = verifier.reapplied(expected: newExpected, elapsed: ContinuousClock.now - started)
            }

            switch action {
            case let .wait(next):
                delay = next
            case let .finished(outcome):
                finished(request, outcome: outcome, verifier: verifier, actual: actual, elapsed: elapsed)
                return
            case .reapply:
                return
            }
        }
    }

    private func finished(
        _ request: Request,
        outcome: SnapVerifier.Outcome,
        verifier: SnapVerifier,
        actual: CGRect?,
        elapsed: Duration
    ) {
        var level = DiagnosticLine.Level.info
        switch outcome {
        case .verified, .windowGone:
            break
        case .gaveUp:
            // 架构 7.2：3 次后仍不一致，接受实际结果，不再算作吸附。
            level = .warning
            markUnsnapped(request.windowID)
        case .userMoved:
            markUnsnapped(request.windowID)
        case .unreadable:
            level = .warning
        }
        Diagnostics.record("snap.\(outcome.rawValue)", level: level, [
            "bundle": request.connection.bundleID, "pid": request.connection.pid, "window": request.windowID,
            "reapplies": verifier.reapplies, "elapsedMs": elapsed,
            "expected": outcome == .verified ? nil : verifier.expected,
            "actual": outcome == .verified ? nil : actual,
        ])
    }

    private func failed(_ request: Request, result: ApplyResult, attempt: Int) {
        markUnsnapped(request.windowID)
        switch result {
        case .gone:
            Diagnostics.record("snap.windowGone", [
                "bundle": request.connection.bundleID, "pid": request.connection.pid, "window": request.windowID,
                "attempt": attempt,
            ])
        case let .failed(step, error):
            Diagnostics.record("snap.failed", level: .warning, [
                "bundle": request.connection.bundleID, "pid": request.connection.pid, "window": request.windowID,
                "attempt": attempt, "step": step, "axError": error.rawValue, "target": request.zoneFrame,
            ])
        case .applied:
            break
        }
    }

    private func finishVerification(_ windowID: CGWindowID) {
        // 被取消时，取消方已经移除了这一项，字典里可能已是新一次吸附的任务。
        guard !Task.isCancelled else { return }
        verifications.removeValue(forKey: windowID)
    }

    /// actual 同时写进登记表：窗口列表和移动通知要过几毫秒才反映新边框，紧接着分配的下一个窗口要靠它计算占用。
    private func markSnapped(_ request: Request, targetFrame: CGRect, actual: CGRect) {
        registry.update(request.windowID) {
            $0.frame = actual
            $0.snap = .snapped(
                displayKey: request.displayKey, zoneIDs: request.zoneIDs,
                zoneFrame: request.zoneFrame, targetFrame: targetFrame
            )
        }
    }

    private func markUnsnapped(_ windowID: CGWindowID) {
        registry.update(windowID) { $0.snap = .unsnapped }
    }
}
