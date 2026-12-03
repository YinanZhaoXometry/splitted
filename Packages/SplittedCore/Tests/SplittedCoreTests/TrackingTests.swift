import CoreGraphics
import Testing
@testable import SplittedCore

@Suite struct WindowClassifierTests {
    @Test func acceptsAPlainDocumentWindow() {
        #expect(WindowClassifier.isStandard(role: "AXWindow", subrole: "AXStandardWindow", isModal: false, hasWindowButtons: true, layer: 0))
    }

    @Test func rejectsDialogsPanelsAndFloatingWindows() {
        #expect(!WindowClassifier.isStandard(role: "AXWindow", subrole: "AXDialog", isModal: false, hasWindowButtons: true, layer: 0))
        #expect(!WindowClassifier.isStandard(role: "AXWindow", subrole: "AXFloatingWindow", isModal: false, hasWindowButtons: true, layer: 0))
        #expect(!WindowClassifier.isStandard(role: "AXWindow", subrole: "AXSystemDialog", isModal: false, hasWindowButtons: true, layer: 0))
        #expect(!WindowClassifier.isStandard(role: "AXSheet", subrole: nil, isModal: false, hasWindowButtons: true, layer: 0))
    }

    @Test func rejectsWindowsWhoseSubroleIsNotReadyYet() {
        #expect(!WindowClassifier.isStandard(role: "AXWindow", subrole: "AXUnknown", isModal: false, hasWindowButtons: true, layer: 0))
        #expect(!WindowClassifier.isStandard(role: "AXWindow", subrole: nil, isModal: false, hasWindowButtons: true, layer: 0))
    }

    /// TextEdit 启动时的“打开”面板：子角色是标准窗口，但没有关闭、最小化、缩放按钮。
    @Test func rejectsPanelsWithoutWindowButtons() {
        #expect(!WindowClassifier.isStandard(
            role: "AXWindow", subrole: "AXStandardWindow", isModal: false, hasWindowButtons: false, layer: 0
        ))
    }

    @Test func rejectsModalWindows() {
        #expect(!WindowClassifier.isStandard(role: "AXWindow", subrole: "AXStandardWindow", isModal: true, hasWindowButtons: true, layer: 0))
    }

    @Test func rejectsWindowsAboveTheNormalLayer() {
        #expect(!WindowClassifier.isStandard(role: "AXWindow", subrole: "AXStandardWindow", isModal: false, hasWindowButtons: true, layer: 3))
    }

    @Test func doesNotRejectWindowsMissingFromTheWindowListYet() {
        #expect(WindowClassifier.isStandard(role: "AXWindow", subrole: "AXStandardWindow", isModal: false, hasWindowButtons: true, layer: nil))
    }
}

@Suite struct WindowIDMatcherTests {
    private let frame = CGRect(x: 100, y: 50, width: 800, height: 600)

    @Test func matchesTheOnlyWindowWithTheSameProcessAndFrame() {
        let entries = [
            WindowListEntry(windowID: 1, pid: 10, layer: 0, frame: frame, isOnScreen: true),
            WindowListEntry(windowID: 2, pid: 11, layer: 0, frame: frame, isOnScreen: true),
            WindowListEntry(windowID: 3, pid: 10, layer: 0, frame: frame.offsetBy(dx: 30, dy: 0), isOnScreen: true),
        ]
        #expect(WindowIDMatcher.match(pid: 10, frame: frame, title: nil, in: entries, excluding: []) == 1)
    }

    @Test func toleratesSubPointDifferences() {
        let entries = [WindowListEntry(windowID: 1, pid: 10, layer: 0, frame: frame.insetBy(dx: 0.5, dy: 0.5), isOnScreen: true)]
        #expect(WindowIDMatcher.match(pid: 10, frame: frame, title: nil, in: entries, excluding: []) == 1)
    }

    @Test func skipsWindowsThatAreAlreadyKnownOrNotOnTheNormalLayer() {
        let entries = [
            WindowListEntry(windowID: 1, pid: 10, layer: 0, frame: frame, isOnScreen: true),
            WindowListEntry(windowID: 2, pid: 10, layer: 0, frame: frame, isOnScreen: true),
            WindowListEntry(windowID: 3, pid: 10, layer: 25, frame: frame, isOnScreen: true),
        ]
        #expect(WindowIDMatcher.match(pid: 10, frame: frame, title: nil, in: entries, excluding: [1]) == 2)
    }

    @Test func usesTheTitleToBreakTies() {
        let entries = [
            WindowListEntry(windowID: 1, pid: 10, layer: 0, frame: frame, isOnScreen: true, title: "Notes"),
            WindowListEntry(windowID: 2, pid: 10, layer: 0, frame: frame, isOnScreen: true, title: "Plan"),
        ]
        #expect(WindowIDMatcher.match(pid: 10, frame: frame, title: "Plan", in: entries, excluding: []) == 2)
    }

    @Test func givesUpWhenTheMatchIsAmbiguous() {
        let entries = [
            WindowListEntry(windowID: 1, pid: 10, layer: 0, frame: frame, isOnScreen: true),
            WindowListEntry(windowID: 2, pid: 10, layer: 0, frame: frame, isOnScreen: true),
        ]
        #expect(WindowIDMatcher.match(pid: 10, frame: frame, title: nil, in: entries, excluding: []) == nil)
        #expect(WindowIDMatcher.match(pid: 10, frame: frame, title: "Plan", in: entries, excluding: []) == nil)
    }

    @Test func returnsNilWithoutCandidates() {
        #expect(WindowIDMatcher.match(pid: 10, frame: frame, title: nil, in: [], excluding: []) == nil)
    }
}

@Suite struct ObserverRetryPolicyTests {
    @Test func backsOffThenRetriesEverySecond() {
        var elapsed: Duration = .zero
        var delays: [Duration] = []
        for attempt in 1...7 {
            let delay = ObserverRetryPolicy.delay(afterAttempt: attempt, elapsed: elapsed)!
            delays.append(delay)
            elapsed += delay
        }
        #expect(delays == [.milliseconds(50), .milliseconds(100), .milliseconds(200), .milliseconds(400), .milliseconds(800), .seconds(1), .seconds(1)])
    }

    @Test func givesUpAfterThirtySeconds() {
        var elapsed: Duration = .zero
        var attempts = 0
        while let delay = ObserverRetryPolicy.delay(afterAttempt: attempts + 1, elapsed: elapsed) {
            attempts += 1
            elapsed += delay
        }
        #expect(elapsed <= .seconds(30))
        #expect(elapsed > .seconds(29))
        // 5 次退避共 1.55 秒，之后每秒一次。
        #expect(attempts == 5 + 28)
    }

    @Test func slowAttemptsCountTowardsTheLimit() {
        #expect(ObserverRetryPolicy.delay(afterAttempt: 1, elapsed: .seconds(29.96)) == nil)
        #expect(ObserverRetryPolicy.delay(afterAttempt: 1, elapsed: .seconds(29.9)) == .milliseconds(50))
    }
}

@Suite struct ReconcilePlanTests {
    private let frame = CGRect(x: 0, y: 25, width: 800, height: 600)

    private func entry(_ id: CGWindowID, pid: pid_t, layer: Int = 0, onScreen: Bool = true, frame: CGRect? = nil, alpha: Double = 1) -> WindowListEntry {
        WindowListEntry(windowID: id, pid: pid, layer: layer, frame: frame ?? self.frame, isOnScreen: onScreen, alpha: alpha)
    }

    @Test func findsVisibleWindowsThatAreNotRegistered() {
        let plan = ReconcilePlan.make(
            entries: [entry(1, pid: 10), entry(2, pid: 10), entry(3, pid: 11)],
            trackedWindows: [1],
            trackedPIDs: [10, 11],
            excludedPIDs: [],
            ignoredWindowIDs: []
        )
        #expect(plan.missing == [10: [2], 11: [3]])
        #expect(plan.untrackedPIDs.isEmpty)
        #expect(plan.vanished.isEmpty)
    }

    @Test func ignoresWindowsThatCannotBeStandard() {
        let plan = ReconcilePlan.make(
            entries: [
                entry(1, pid: 10, onScreen: false),
                entry(2, pid: 10, layer: 25),
                entry(3, pid: 10, alpha: 0),
                entry(4, pid: 10, frame: CGRect(x: 0, y: 0, width: 30, height: 600)),
            ],
            trackedWindows: [],
            trackedPIDs: [10],
            excludedPIDs: [],
            ignoredWindowIDs: []
        )
        #expect(plan.missing.isEmpty)
    }

    @Test func skipsExcludedProcessesAndIgnoredWindows() {
        let plan = ReconcilePlan.make(
            entries: [entry(1, pid: 10), entry(2, pid: 99), entry(3, pid: 10)],
            trackedWindows: [],
            trackedPIDs: [10],
            excludedPIDs: [99],
            ignoredWindowIDs: [3]
        )
        #expect(plan.missing == [10: [1]])
        #expect(plan.untrackedPIDs.isEmpty)
    }

    @Test func reportsProcessesThatAreNotTrackedYet() {
        let plan = ReconcilePlan.make(
            entries: [entry(1, pid: 10), entry(2, pid: 12)],
            trackedWindows: [],
            trackedPIDs: [10],
            excludedPIDs: [],
            ignoredWindowIDs: []
        )
        #expect(plan.missing == [10: [1]])
        #expect(plan.untrackedPIDs == [12])
    }

    @Test func treatsOnlyWindowsMissingFromTheWholeListAsVanished() {
        // 窗口 2 在其他桌面或已最小化：不可见但仍在列表里，不能当作已关闭。
        let plan = ReconcilePlan.make(
            entries: [entry(1, pid: 10), entry(2, pid: 10, onScreen: false)],
            trackedWindows: [1, 2, 3],
            trackedPIDs: [10],
            excludedPIDs: [],
            ignoredWindowIDs: []
        )
        #expect(plan.vanished == [3])
        #expect(plan.missing.isEmpty)
    }
}
