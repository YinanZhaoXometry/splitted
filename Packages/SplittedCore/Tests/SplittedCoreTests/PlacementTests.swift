import CoreGraphics
import Foundation
import Testing
@testable import SplittedCore

private let mainDisplay = DisplayGeometry(
    key: "main",
    frame: CGRect(x: 0, y: 0, width: 1800, height: 1169),
    visibleFrame: CGRect(x: 0, y: 33, width: 1800, height: 1136)
)
private let sideDisplay = DisplayGeometry(
    key: "side",
    frame: CGRect(x: 1800, y: 0, width: 1440, height: 900),
    visibleFrame: CGRect(x: 1800, y: 25, width: 1440, height: 875)
)

/// “左大右二”：左 = 1，右上 = 2，右下 = 3。
private let zones = LayoutTemplate.mainLeftTwoRight.makeZones()
private let layouts = LayoutsFile(displays: [
    DisplayLayout(displayKey: mainDisplay.key, layout: Layout(name: "Main", zones: zones)),
])

private func zone(_ priority: Int) -> Zone {
    zones.first { $0.priority == priority }!
}

private func zoneFrame(_ priority: Int) -> CGRect {
    ZoneEngine.frame(of: zone(priority).rect, in: mainDisplay.visibleFrame)
}

private func candidate(
    frame: CGRect? = CGRect(x: 200, y: 200, width: 800, height: 600),
    isStandard: Bool = true,
    isFullScreen: Bool = false,
    isMinimized: Bool = false,
    isAppHidden: Bool = false
) -> PlacementCandidate {
    PlacementCandidate(
        isStandard: isStandard, isFullScreen: isFullScreen, isMinimized: isMinimized, isAppHidden: isAppHidden, frame: frame
    )
}

private func target(of decision: PlacementDecision) -> PlacementTarget? {
    if case let .place(target) = decision { return target }
    return nil
}

/// 把一个窗口吸附到决定的分区，实际边框和目标一致。
private func snapped(_ target: PlacementTarget) -> SnappedWindow {
    SnappedWindow(zoneIDs: [target.zone.id], targetFrame: target.frame, actualFrame: target.frame)
}

@Suite struct AutoPlacementTests {
    /// PRD 4.4 验收：依次打开三个窗口落在左、右上、右下；第四个叠放在左侧；关掉右上的窗口后，新窗口落进右上。
    @Test func fillsZonesByPriorityThenStacksOnTheFirst() throws {
        var windows: [String: SnappedWindow] = [:]
        for (name, priority) in [("Safari", 1), ("Terminal", 2), ("Notes", 3)] {
            let target = try #require(target(of: AutoPlacement.decide(
                candidate(), displays: [mainDisplay], layouts: layouts, snappedWindows: Array(windows.values)
            )))
            #expect(target.zone.priority == priority)
            #expect(target.frame == zoneFrame(priority))
            #expect(!target.isStacked)
            windows[name] = snapped(target)
        }

        let fourth = try #require(target(of: AutoPlacement.decide(
            candidate(), displays: [mainDisplay], layouts: layouts, snappedWindows: Array(windows.values)
        )))
        #expect(fourth.zone.priority == 1)
        #expect(fourth.isStacked)
        windows["Fourth"] = snapped(fourth)

        windows["Terminal"] = nil
        let afterClosing = try #require(target(of: AutoPlacement.decide(
            candidate(), displays: [mainDisplay], layouts: layouts, snappedWindows: Array(windows.values)
        )))
        #expect(afterClosing.zone.priority == 2)
    }

    /// PRD 4.5 验收：最小化右上分区的窗口后（调用方不再把它算作可见），新窗口落进右上。
    @Test func aMinimizedWindowFreesItsZone() throws {
        let left = SnappedWindow(zoneIDs: [zone(1).id], targetFrame: zoneFrame(1), actualFrame: zoneFrame(1))
        let bottom = SnappedWindow(zoneIDs: [zone(3).id], targetFrame: zoneFrame(3), actualFrame: zoneFrame(3))
        let target = try #require(target(of: AutoPlacement.decide(
            candidate(), displays: [mainDisplay], layouts: layouts, snappedWindows: [left, bottom]
        )))
        #expect(target.zone.priority == 2)
    }

    /// PRD 4.5 验收：把左侧窗口拖到屏幕中间不吸附，再开新窗口，新窗口落进左侧。
    @Test func aWindowDraggedOutOfItsZoneFreesIt() throws {
        let dragged = SnappedWindow(
            zoneIDs: [zone(1).id], targetFrame: zoneFrame(1), actualFrame: zoneFrame(1).offsetBy(dx: 300, dy: 120)
        )
        let target = try #require(target(of: AutoPlacement.decide(
            candidate(), displays: [mainDisplay], layouts: layouts, snappedWindows: [dragged]
        )))
        #expect(target.zone.priority == 1)
        #expect(!target.isStacked)
    }

    @Test func aSpanningWindowOccupiesEveryZoneItCovers() throws {
        let right = zoneFrame(2).union(zoneFrame(3))
        let spanning = SnappedWindow(zoneIDs: [zone(2).id, zone(3).id], targetFrame: right, actualFrame: right)
        let left = SnappedWindow(zoneIDs: [zone(1).id], targetFrame: zoneFrame(1), actualFrame: zoneFrame(1))
        let target = try #require(target(of: AutoPlacement.decide(
            candidate(), displays: [mainDisplay], layouts: layouts, snappedWindows: [spanning, left]
        )))
        #expect(target.isStacked)
        #expect(target.zone.priority == 1)
    }

    /// PRD 4.4 规则 3：用窗口中心点所在显示器的布局；没有布局就不处理。
    @Test func usesTheLayoutOfTheDisplayUnderTheWindowCenter() throws {
        let sideZones = LayoutTemplate.twoColumns.makeZones()
        var both = layouts
        both.setLayout(Layout(name: "Side", zones: sideZones), forDisplayKey: sideDisplay.key)
        let onSide = candidate(frame: CGRect(x: 1700, y: 100, width: 800, height: 600))
        let target = try #require(target(of: AutoPlacement.decide(
            onSide, displays: [mainDisplay, sideDisplay], layouts: both, snappedWindows: []
        )))
        #expect(target.displayKey == sideDisplay.key)
        #expect(target.frame == CGRect(x: 1800, y: 25, width: 720, height: 875))

        #expect(AutoPlacement.decide(onSide, displays: [mainDisplay, sideDisplay], layouts: layouts, snappedWindows: [])
            == .skip(.noLayout))
    }

    @Test func occupancyOnAnotherDisplayDoesNotCount() throws {
        var both = layouts
        both.setLayout(Layout(name: "Side", zones: LayoutTemplate.twoColumns.makeZones()), forDisplayKey: sideDisplay.key)
        let sideZone = both.layout(forDisplayKey: sideDisplay.key)!.zones[0]
        let sideFrame = ZoneEngine.frame(of: sideZone.rect, in: sideDisplay.visibleFrame)
        let onSide = SnappedWindow(zoneIDs: [sideZone.id], targetFrame: sideFrame, actualFrame: sideFrame)
        let target = try #require(target(of: AutoPlacement.decide(
            candidate(), displays: [mainDisplay, sideDisplay], layouts: both, snappedWindows: [onSide]
        )))
        #expect(target.zone.priority == 1)
        #expect(!target.isStacked)
    }

    @Test func skipsWindowsThatAreNotForAutoPlacement() {
        func decide(_ candidate: PlacementCandidate) -> PlacementDecision {
            AutoPlacement.decide(candidate, displays: [mainDisplay], layouts: layouts, snappedWindows: [])
        }
        #expect(decide(candidate(isStandard: false)) == .skip(.notStandard))
        #expect(decide(candidate(isFullScreen: true)) == .skip(.fullScreen))
        #expect(decide(candidate(isMinimized: true)) == .skip(.minimized))
        #expect(decide(candidate(isAppHidden: true)) == .skip(.appHidden))
        #expect(decide(candidate(frame: nil)) == .skip(.noFrame))
        #expect(decide(candidate(frame: CGRect(x: -5000, y: 0, width: 100, height: 100))) == .skip(.offScreen))
    }

    @Test func anEmptyLayoutIsTreatedAsNoLayout() {
        let empty = LayoutsFile(displays: [DisplayLayout(displayKey: mainDisplay.key, layout: Layout(name: "Empty", zones: []))])
        #expect(AutoPlacement.decide(candidate(), displays: [mainDisplay], layouts: empty, snappedWindows: [])
            == .skip(.noLayout))
    }
}

@Suite struct AdoptionTests {
    /// PRD 4.5 验收：退出并重启 Splitted，原本吸附好的窗口仍被认作占用。
    @Test func recognizesWindowsThatSitInAZone() throws {
        let adopted = try #require(AutoPlacement.adoption(
            of: zoneFrame(2).insetBy(dx: 1, dy: 1), displays: [mainDisplay], layouts: layouts
        ))
        #expect(adopted.displayKey == mainDisplay.key)
        #expect(adopted.span.zones.map(\.priority) == [2])
    }

    @Test func recognizesSpanningWindows() throws {
        let adopted = try #require(AutoPlacement.adoption(
            of: zoneFrame(2).union(zoneFrame(3)), displays: [mainDisplay], layouts: layouts
        ))
        #expect(Set(adopted.span.zones.map(\.priority)) == [2, 3])
    }

    @Test func ignoresWindowsElsewhere() {
        #expect(AutoPlacement.adoption(
            of: CGRect(x: 200, y: 200, width: 800, height: 600), displays: [mainDisplay], layouts: layouts
        ) == nil)
        #expect(AutoPlacement.adoption(
            of: CGRect(x: 1800, y: 25, width: 720, height: 875), displays: [mainDisplay, sideDisplay], layouts: layouts
        ) == nil)
    }
}

@Suite struct SnapRevalidationTests {
    private func isValid(_ ids: Set<Zone.ID>, _ frame: CGRect, displays: [DisplayGeometry] = [mainDisplay], layouts: LayoutsFile = layouts) -> Bool {
        AutoPlacement.isSnapStillValid(
            zoneIDs: ids, zoneFrame: frame, displayKey: mainDisplay.key, displays: displays, layouts: layouts
        )
    }

    @Test func staysValidWhileNothingChanges() {
        #expect(isValid([zone(1).id], zoneFrame(1)))
        #expect(isValid([zone(2).id, zone(3).id], zoneFrame(2).union(zoneFrame(3))))
    }

    @Test func becomesInvalidWhenTheVisibleFrameChanges() {
        var dockLeft = mainDisplay
        dockLeft.visibleFrame = CGRect(x: 80, y: 33, width: 1720, height: 1136)
        #expect(!isValid([zone(1).id], zoneFrame(1), displays: [dockLeft]))
    }

    @Test func becomesInvalidWhenAZoneIsDeletedOrMoved() {
        let withoutRight = LayoutsFile(displays: [
            DisplayLayout(displayKey: mainDisplay.key, layout: Layout(name: "Main", zones: zones.filter { $0.priority == 1 })),
        ])
        #expect(!isValid([zone(2).id], zoneFrame(2), layouts: withoutRight))

        var moved = zones
        moved[0].rect.width = 0.5
        let resized = LayoutsFile(displays: [DisplayLayout(displayKey: mainDisplay.key, layout: Layout(name: "Main", zones: moved))])
        #expect(!isValid([zone(1).id], zoneFrame(1), layouts: resized))
    }

    @Test func becomesInvalidWhenTheDisplayIsGone() {
        #expect(!isValid([zone(1).id], zoneFrame(1), displays: [sideDisplay]))
    }
}

@Suite struct WindowFitTests {
    private let target = CGRect(x: 1200, y: 33, width: 600, height: 568)
    private let visible = mainDisplay.visibleFrame

    @Test func acceptsTheTargetWhenTheAppTookTheSize() {
        let size = CGSize(width: 601, height: 567)
        #expect(WindowFit.expectedFrame(target: target, appliedSize: size, isResizable: true, visibleFrame: visible) == target)
    }

    /// Terminal 这类按字符网格调整大小的窗口：用应用接受的尺寸，左上角对齐分区。
    @Test func keepsTheTopLeftWhenTheAppRoundedTheSize() {
        let size = CGSize(width: 593, height: 556)
        #expect(WindowFit.expectedFrame(target: target, appliedSize: size, isResizable: true, visibleFrame: visible)
            == CGRect(origin: target.origin, size: size))
    }

    @Test func centersWindowsThatCannotBeResized() {
        let size = CGSize(width: 300, height: 200)
        #expect(WindowFit.expectedFrame(target: target, appliedSize: size, isResizable: false, visibleFrame: visible)
            == CGRect(x: 1350, y: 217, width: 300, height: 200))
    }
}

@Suite struct SnapVerifierTests {
    private let expected = CGRect(x: 0, y: 33, width: 1200, height: 1136)
    private let restored = CGRect(x: 300, y: 200, width: 900, height: 700)

    @Test func readsBackAtEveryCheckpointAndFinishesVerified() {
        var verifier = SnapVerifier(expected: expected)
        #expect(SnapVerifier.firstDelay == .milliseconds(50))
        #expect(verifier.check(actual: expected, elapsed: .milliseconds(50), userInteracted: false) == .wait(.milliseconds(100)))
        #expect(verifier.check(actual: expected, elapsed: .milliseconds(150), userInteracted: false) == .wait(.milliseconds(250)))
        #expect(verifier.check(actual: expected, elapsed: .milliseconds(400), userInteracted: false) == .wait(.milliseconds(400)))
        #expect(verifier.check(actual: expected, elapsed: .milliseconds(800), userInteracted: false) == .wait(.milliseconds(700)))
        #expect(verifier.check(actual: expected, elapsed: .milliseconds(1500), userInteracted: false) == .finished(.verified))
    }

    @Test func waitsForTheNextCheckpointWhenAReadArrivesLate() {
        var verifier = SnapVerifier(expected: expected)
        #expect(verifier.check(actual: expected, elapsed: .milliseconds(170), userInteracted: false) == .wait(.milliseconds(230)))
    }

    @Test func toleratesTwoPoints() {
        var verifier = SnapVerifier(expected: expected)
        let nearly = expected.insetBy(dx: 1, dy: 2)
        #expect(verifier.check(actual: nearly, elapsed: .milliseconds(50), userInteracted: false) == .wait(.milliseconds(100)))
    }

    /// 应用自己恢复了上次的位置：重新设置，之后仍按原来的回读点检查。
    @Test func reappliesWhenTheAppMovesTheWindowBack() {
        var verifier = SnapVerifier(expected: expected)
        #expect(verifier.check(actual: restored, elapsed: .milliseconds(150), userInteracted: false) == .reapply)
        #expect(verifier.reapplied(expected: expected, elapsed: .milliseconds(160)) == .wait(.milliseconds(240)))
        #expect(verifier.reapplies == 1)
        #expect(verifier.check(actual: expected, elapsed: .milliseconds(400), userInteracted: false) == .wait(.milliseconds(400)))
    }

    @Test func givesUpAfterThreeReapplies() {
        var verifier = SnapVerifier(expected: expected)
        var elapsed = Duration.milliseconds(50)
        for _ in 0..<SnapVerifier.maxReapplies {
            #expect(verifier.check(actual: restored, elapsed: elapsed, userInteracted: false) == .reapply)
            guard case let .wait(delay) = verifier.reapplied(expected: expected, elapsed: elapsed) else {
                Issue.record("expected another read")
                return
            }
            elapsed += delay
        }
        #expect(verifier.check(actual: restored, elapsed: elapsed, userInteracted: false) == .finished(.gaveUp))
    }

    @Test func confirmsOnceMoreAfterReapplyingAtTheLastCheckpoint() {
        var verifier = SnapVerifier(expected: expected)
        #expect(verifier.check(actual: restored, elapsed: .milliseconds(1500), userInteracted: false) == .reapply)
        #expect(verifier.reapplied(expected: expected, elapsed: .milliseconds(1510)) == .wait(SnapVerifier.settleDelay))
        #expect(verifier.check(actual: expected, elapsed: .milliseconds(1660), userInteracted: false) == .finished(.verified))
    }

    /// 重新设置后应用接受的尺寸变了（例如换了字符网格），之后按新的期望边框比较。
    @Test func comparesAgainstTheLatestExpectedFrame() {
        var verifier = SnapVerifier(expected: expected)
        let rounded = CGRect(x: 0, y: 33, width: 1193, height: 1130)
        #expect(verifier.check(actual: restored, elapsed: .milliseconds(50), userInteracted: false) == .reapply)
        _ = verifier.reapplied(expected: rounded, elapsed: .milliseconds(55))
        #expect(verifier.expected == rounded)
        #expect(verifier.check(actual: rounded, elapsed: .milliseconds(150), userInteracted: false) == .wait(.milliseconds(250)))
    }

    /// PRD 4.4：校验期里用户手动移动了窗口，停止校验，不和用户抢。
    @Test func stopsWhenTheUserMovedTheWindow() {
        var verifier = SnapVerifier(expected: expected)
        #expect(verifier.check(actual: restored, elapsed: .milliseconds(400), userInteracted: true) == .finished(.userMoved))
    }

    @Test func aClickThatDoesNotMoveTheWindowDoesNotStopVerification() {
        var verifier = SnapVerifier(expected: expected)
        #expect(verifier.check(actual: expected, elapsed: .milliseconds(400), userInteracted: true) == .wait(.milliseconds(400)))
    }

    @Test func skipsAFailedReadUntilTheLastCheckpoint() {
        let verifier = SnapVerifier(expected: expected)
        #expect(verifier.skipped(elapsed: .milliseconds(400)) == .wait(.milliseconds(400)))
        #expect(verifier.skipped(elapsed: .milliseconds(1500)) == .finished(.unreadable))
    }

    @Test func finishesWhenTheWindowIsGone() {
        var verifier = SnapVerifier(expected: expected)
        #expect(verifier.check(actual: nil, elapsed: .milliseconds(50), userInteracted: false) == .finished(.windowGone))
    }
}
