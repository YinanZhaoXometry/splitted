import CoreGraphics
import Foundation
import Testing
@testable import SplittedCore

private let mainGeometry = DisplayGeometry(
    key: "main",
    frame: CGRect(x: 0, y: 0, width: 1800, height: 1169),
    visibleFrame: CGRect(x: 0, y: 33, width: 1800, height: 1136)
)
private let sideGeometry = DisplayGeometry(
    key: "side",
    frame: CGRect(x: 1800, y: 0, width: 1440, height: 900),
    visibleFrame: CGRect(x: 1800, y: 25, width: 1440, height: 875)
)

/// “左大右二”：左 = 1，右上 = 2，右下 = 3。
private let mainZones = LayoutTemplate.mainLeftTwoRight.makeZones()
/// 四宫格：左上 = 1，右上 = 2，左下 = 3，右下 = 4。
private let sideZones = LayoutTemplate.quadrants.makeZones()
private let mainDisplay = DragDisplay(geometry: mainGeometry, zones: mainZones)
private let sideDisplay = DragDisplay(geometry: sideGeometry, zones: sideZones)

private let windowID: CGWindowID = 42
private let startFrame = CGRect(x: 300, y: 300, width: 800, height: 600)

private func frame(_ zones: [Zone], _ priority: Int, on geometry: DisplayGeometry = mainGeometry) -> CGRect {
    ZoneEngine.frame(of: zones.first { $0.priority == priority }!.rect, in: geometry.visibleFrame)
}

private func center(_ rect: CGRect) -> CGPoint {
    CGPoint(x: rect.midX, y: rect.midY)
}

/// 左大右二里各分区的中心点。
private let left = center(frame(mainZones, 1))
private let topRight = center(frame(mainZones, 2))
private let bottomRight = center(frame(mainZones, 3))
/// 菜单栏里，不在任何分区里。
private let menuBar = CGPoint(x: 900, y: 10)

private func priorities(_ target: DragTarget?) -> [Int] {
    target?.zones.map(\.priority) ?? []
}

/// 按下窗口并让它开始移动，光标停在 point。
private func movingSession(
    at point: CGPoint = menuBar,
    optionDown: Bool = false,
    displays: [DragDisplay] = [mainDisplay, sideDisplay]
) -> DragSession {
    var session = DragSession()
    _ = session.press(windowID: windowID, frame: startFrame, at: point, optionDown: optionDown, displays: displays)
    let effect = session.windowFrameChanged(startFrame.offsetBy(dx: 5, dy: 0))
    #expect(effect == .began)
    return session
}

@Suite struct DragSessionTests {
    // MARK: - 移动还是改大小（架构 6.2 第 2 点）

    @Test func aWindowMovingAfterThePressBeginsTheDrag() {
        var session = DragSession()
        #expect(session.press(windowID: windowID, frame: startFrame, at: left, optionDown: false, displays: [mainDisplay]) == .none)
        #expect(session.phase == .pressed)
        #expect(session.windowID == windowID)
        #expect(!session.isActive)

        #expect(session.windowFrameChanged(startFrame) == .none)
        #expect(session.phase == .pressed)

        #expect(session.windowFrameChanged(startFrame.offsetBy(dx: 10, dy: 4)) == .began)
        #expect(session.phase == .moving)
        #expect(session.isActive)
        #expect(priorities(session.target) == [1])
        #expect(session.displays == [mainDisplay])
    }

    @Test func aSizeChangeAfterThePressIsAResize() {
        var session = DragSession()
        _ = session.press(windowID: windowID, frame: startFrame, at: left, optionDown: false, displays: [mainDisplay])
        // 拖左边缘：原点和宽度一起变。
        let resized = CGRect(x: 290, y: 300, width: 810, height: 600)
        #expect(session.windowFrameChanged(resized) == .ended(.resized))
        #expect(session.phase == .idle)
        #expect(session.windowID == nil)
        // 结束后再来的事件不起作用。
        #expect(session.windowFrameChanged(startFrame.offsetBy(dx: 50, dy: 0)) == .none)
        #expect(session.release(at: left, optionDown: false) == .none)
    }

    @Test func releasingWithoutMovingIsAClick() {
        var session = DragSession()
        _ = session.press(windowID: windowID, frame: startFrame, at: left, optionDown: false, displays: [mainDisplay])
        #expect(session.pointerMoved(to: topRight, optionDown: false) == .none)
        #expect(session.target == nil)
        #expect(session.release(at: topRight, optionDown: false) == .ended(.released))
        #expect(session.phase == .idle)
    }

    @Test func sizeChangesWhileMovingAreIgnored() {
        var session = movingSession(at: left)
        #expect(session.windowFrameChanged(CGRect(x: 0, y: 0, width: 100, height: 100)) == .none)
        #expect(session.phase == .moving)
    }

    // MARK: - 拖动吸附（PRD 4.2）

    @Test func theZoneUnderTheCursorIsHighlightedAndSnappedOnRelease() throws {
        var session = movingSession()
        #expect(session.target == nil)

        #expect(session.pointerMoved(to: topRight, optionDown: false) == .targetChanged)
        #expect(priorities(session.target) == [2])
        #expect(session.pointerMoved(to: topRight.applying(.init(translationX: 5, y: 5)), optionDown: false) == .none)
        #expect(session.pointerMoved(to: bottomRight, optionDown: false) == .targetChanged)

        let effect = session.release(at: bottomRight, optionDown: false)
        guard case let .ended(.snap(target)) = effect else {
            Issue.record("expected a snap, got \(effect)")
            return
        }
        #expect(target.displayKey == mainGeometry.key)
        #expect(target.visibleFrame == mainGeometry.visibleFrame)
        #expect(target.frame == frame(mainZones, 3))
        #expect(priorities(target) == [3])
        #expect(!target.isSpan)
        #expect(session.phase == .idle)
        #expect(session.target == nil)
    }

    @Test func leavingAllZonesClearsTheHighlightAndReleasingLeavesTheWindow() {
        var session = movingSession(at: left)
        #expect(priorities(session.target) == [1])
        #expect(session.pointerMoved(to: menuBar, optionDown: false) == .targetChanged)
        #expect(session.target == nil)
        #expect(session.release(at: menuBar, optionDown: false) == .ended(.dropped))
    }

    @Test func theReleasePointDecidesTheZone() {
        var session = movingSession(at: left)
        let effect = session.release(at: topRight, optionDown: false)
        guard case let .ended(.snap(target)) = effect else {
            Issue.record("expected a snap, got \(effect)")
            return
        }
        #expect(priorities(target) == [2])
    }

    @Test func overlappingZonesHighlightTheSmallest() {
        let big = Zone(rect: NormalizedRect(x: 0, y: 0, width: 1, height: 1), priority: 1)
        let small = Zone(rect: NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), priority: 2)
        let display = DragDisplay(geometry: mainGeometry, zones: [big, small])
        var session = movingSession(displays: [display])
        _ = session.pointerMoved(to: center(mainGeometry.visibleFrame), optionDown: false)
        #expect(session.target?.zones == [small])
        _ = session.pointerMoved(to: CGPoint(x: 50, y: 100), optionDown: false)
        #expect(session.target?.zones == [big])
    }

    @Test func zonesOnTheOtherDisplayAreHitToo() {
        var session = movingSession()
        let bottomRightOfSide = center(frame(sideZones, 4, on: sideGeometry))
        _ = session.pointerMoved(to: bottomRightOfSide, optionDown: false)
        #expect(session.target?.displayKey == sideGeometry.key)
        #expect(session.target?.frame == frame(sideZones, 4, on: sideGeometry))
    }

    @Test func aDisplayWithoutALayoutHasNoZones() {
        var session = movingSession(displays: [mainDisplay])
        _ = session.pointerMoved(to: center(sideGeometry.visibleFrame), optionDown: false)
        #expect(session.target == nil)
        #expect(session.release(at: center(sideGeometry.visibleFrame), optionDown: false) == .ended(.dropped))
    }

    // MARK: - Esc（PRD 4.2 第 5 点、架构 6.2 第 4 点）

    @Test func escapeCancelsAnActiveDrag() {
        var session = movingSession(at: left)
        #expect(session.escape() == .ended(.cancelled))
        #expect(session.phase == .idle)
        #expect(session.target == nil)
        // 窗口之后照样被系统拖着走，松手时不吸附。
        #expect(session.pointerMoved(to: topRight, optionDown: false) == .none)
        #expect(session.release(at: topRight, optionDown: false) == .none)
    }

    @Test func escapeIsOnlyInterceptedWhileMoving() {
        var session = DragSession()
        #expect(session.escape() == .none)
        _ = session.press(windowID: windowID, frame: startFrame, at: left, optionDown: false, displays: [mainDisplay])
        #expect(session.escape() == .none)
        #expect(session.phase == .pressed)
    }

    @Test func cancelEndsAnySession() {
        var idle = DragSession()
        #expect(idle.cancel() == .none)

        var pressed = DragSession()
        _ = pressed.press(windowID: windowID, frame: startFrame, at: left, optionDown: false, displays: [mainDisplay])
        #expect(pressed.cancel() == .ended(.cancelled))
        #expect(pressed.phase == .idle)

        var moving = movingSession(at: left)
        #expect(moving.cancel() == .ended(.cancelled))
        #expect(moving.windowID == nil)
    }

    // MARK: - Option 跨区（PRD 4.3）

    /// PRD 4.3 验收：在“左大右二”里从右上拖到右下，松手后窗口填满整个右侧。
    @Test func spanningFromTopRightToBottomRightFillsTheRightColumn() {
        var session = movingSession(at: topRight)
        #expect(session.optionChanged(true) == .targetChanged)
        #expect(session.phase == .spanning)
        #expect(session.target?.isSpan == true)
        #expect(priorities(session.target) == [2])

        #expect(session.pointerMoved(to: bottomRight, optionDown: true) == .targetChanged)
        #expect(priorities(session.target) == [2, 3])

        let effect = session.release(at: bottomRight, optionDown: true)
        guard case let .ended(.snap(target)) = effect else {
            Issue.record("expected a snap, got \(effect)")
            return
        }
        #expect(target.frame == frame(mainZones, 2).union(frame(mainZones, 3)))
        #expect(target.frame.maxX == mainGeometry.visibleFrame.maxX)
        #expect(target.frame.height == mainGeometry.visibleFrame.height)
        #expect(priorities(target) == [2, 3])
        #expect(target.isSpan)
    }

    /// PRD 4.3 验收：在四宫格里从左上拖到右下，窗口填满整个屏幕，四个分区都被占用。
    @Test func spanningAcrossQuadrantsCoversAllFour() {
        let topLeft = center(frame(sideZones, 1, on: sideGeometry))
        let bottomRightOfSide = center(frame(sideZones, 4, on: sideGeometry))
        var session = movingSession(at: topLeft, displays: [sideDisplay])
        _ = session.pointerMoved(to: topLeft, optionDown: true)
        let effect = session.release(at: bottomRightOfSide, optionDown: true)
        guard case let .ended(.snap(target)) = effect else {
            Issue.record("expected a snap, got \(effect)")
            return
        }
        #expect(target.frame == sideGeometry.visibleFrame)
        #expect(priorities(target) == [1, 2, 3, 4])
    }

    /// PRD 4.3 验收：中途松开 Option，只高亮光标所在的一个分区。
    @Test func releasingOptionReturnsToASingleZone() {
        var session = movingSession(at: topRight)
        _ = session.pointerMoved(to: topRight, optionDown: true)
        _ = session.pointerMoved(to: bottomRight, optionDown: true)
        #expect(priorities(session.target) == [2, 3])

        #expect(session.optionChanged(false) == .targetChanged)
        #expect(session.phase == .moving)
        #expect(priorities(session.target) == [3])
        #expect(session.target?.isSpan == false)

        // 再按下 Option，起点是此刻光标所在的分区，不是上一次的起点。
        _ = session.optionChanged(true)
        _ = session.pointerMoved(to: left, optionDown: true)
        #expect(priorities(session.target) == [1, 2, 3])
        #expect(session.target?.frame == mainGeometry.visibleFrame)
    }

    @Test func releasingOptionBeforeTheMouseSnapsToOneZone() {
        var session = movingSession(at: topRight)
        _ = session.pointerMoved(to: topRight, optionDown: true)
        _ = session.pointerMoved(to: bottomRight, optionDown: true)
        let effect = session.release(at: bottomRight, optionDown: false)
        guard case let .ended(.snap(target)) = effect else {
            Issue.record("expected a snap, got \(effect)")
            return
        }
        #expect(priorities(target) == [3])
        #expect(!target.isSpan)
    }

    /// PRD 4.3 第 1 点：按下 Option 时光标不在任何分区里，就以之后第一个进入的分区为起点。
    @Test func optionOutsideAllZonesAnchorsOnTheFirstZoneEntered() {
        var session = movingSession(at: menuBar)
        #expect(session.optionChanged(true) == .none)
        #expect(session.phase == .spanning)
        #expect(session.target == nil)

        _ = session.pointerMoved(to: topRight, optionDown: true)
        #expect(priorities(session.target) == [2])
        _ = session.pointerMoved(to: bottomRight, optionDown: true)
        #expect(priorities(session.target) == [2, 3])
    }

    @Test func leavingAllZonesWhileSpanningKeepsTheAnchor() {
        var session = movingSession(at: topRight)
        _ = session.pointerMoved(to: topRight, optionDown: true)
        _ = session.pointerMoved(to: menuBar, optionDown: true)
        #expect(session.target == nil)
        #expect(session.release(at: menuBar, optionDown: true) == .ended(.dropped))

        var resumed = movingSession(at: topRight)
        _ = resumed.pointerMoved(to: topRight, optionDown: true)
        _ = resumed.pointerMoved(to: menuBar, optionDown: true)
        _ = resumed.pointerMoved(to: bottomRight, optionDown: true)
        #expect(priorities(resumed.target) == [2, 3])
    }

    @Test func optionHeldBeforeTheMoveStartsSpansFromTheFirstSample() {
        var session = movingSession(at: topRight, optionDown: true)
        #expect(session.phase == .spanning)
        #expect(session.target?.isSpan == true)
        _ = session.pointerMoved(to: bottomRight, optionDown: true)
        #expect(priorities(session.target) == [2, 3])
    }

    @Test func optionStateIsAlsoReadFromMouseEvents() {
        var session = movingSession(at: topRight)
        // 安全输入时收不到修饰键变化事件，只能从拖动事件的标志里读。
        _ = session.pointerMoved(to: topRight, optionDown: true)
        #expect(session.phase == .spanning)
        _ = session.pointerMoved(to: topRight, optionDown: false)
        #expect(session.phase == .moving)
    }

    @Test func spanningOntoAnotherDisplayStartsOverThere() {
        let topLeftOfSide = center(frame(sideZones, 1, on: sideGeometry))
        let topRightOfSide = center(frame(sideZones, 2, on: sideGeometry))
        var session = movingSession(at: topRight)
        _ = session.pointerMoved(to: topRight, optionDown: true)
        _ = session.pointerMoved(to: topLeftOfSide, optionDown: true)
        #expect(session.target?.displayKey == sideGeometry.key)
        #expect(priorities(session.target) == [1])
        _ = session.pointerMoved(to: topRightOfSide, optionDown: true)
        #expect(priorities(session.target) == [1, 2])
    }

    @Test func overlappingZonesInsideASpanAreIncluded() {
        let leftHalf = Zone(rect: NormalizedRect(x: 0, y: 0, width: 0.5, height: 1), priority: 1)
        let rightHalf = Zone(rect: NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 1), priority: 2)
        let middle = Zone(rect: NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.25), priority: 3)
        let display = DragDisplay(geometry: mainGeometry, zones: [leftHalf, rightHalf, middle])
        var session = movingSession(at: CGPoint(x: 100, y: 1000), displays: [display])
        _ = session.optionChanged(true)
        _ = session.pointerMoved(to: CGPoint(x: 1700, y: 1000), optionDown: true)
        #expect(priorities(session.target) == [1, 2, 3])
    }

    @Test func pressingAgainStartsAFreshSession() {
        var session = movingSession(at: topRight)
        _ = session.pointerMoved(to: topRight, optionDown: true)
        _ = session.press(windowID: 7, frame: startFrame, at: left, optionDown: false, displays: [mainDisplay])
        #expect(session.phase == .pressed)
        #expect(session.windowID == 7)
        #expect(session.target == nil)
        #expect(session.windowFrameChanged(startFrame.offsetBy(dx: 0, dy: 3)) == .began)
        #expect(priorities(session.target) == [1])
        #expect(session.target?.isSpan == false)
    }
}

@Suite struct WindowUnderCursorTests {
    private let ownPID: pid_t = 99

    private func entry(_ id: CGWindowID, pid: pid_t = 10, layer: Int = 0, frame: CGRect, alpha: Double = 1) -> WindowListEntry {
        WindowListEntry(windowID: id, pid: pid, layer: layer, frame: frame, isOnScreen: true, alpha: alpha)
    }

    @Test func theFrontmostNormalWindowWins() {
        let entries = [
            entry(1, frame: CGRect(x: 0, y: 0, width: 100, height: 100)),
            entry(2, frame: CGRect(x: 50, y: 50, width: 400, height: 400)),
            entry(3, frame: CGRect(x: 0, y: 0, width: 1000, height: 1000)),
        ]
        #expect(DragTargeting.windowUnder(CGPoint(x: 60, y: 60), in: entries, excludingPID: ownPID)?.windowID == 1)
        #expect(DragTargeting.windowUnder(CGPoint(x: 200, y: 200), in: entries, excludingPID: ownPID)?.windowID == 2)
        #expect(DragTargeting.windowUnder(CGPoint(x: 900, y: 900), in: entries, excludingPID: ownPID)?.windowID == 3)
        #expect(DragTargeting.windowUnder(CGPoint(x: 1200, y: 10), in: entries, excludingPID: ownPID) == nil)
    }

    @Test func overlaysMenusAndInvisibleWindowsAreSkipped() {
        let entries = [
            // Splitted 自己的分区面板。
            entry(1, pid: ownPID, layer: 3, frame: CGRect(x: 0, y: 0, width: 1000, height: 1000)),
            // 菜单栏、程序坞这类层级不为 0 的窗口。
            entry(2, pid: 20, layer: 24, frame: CGRect(x: 0, y: 0, width: 1000, height: 30)),
            entry(3, pid: 30, frame: CGRect(x: 0, y: 0, width: 1000, height: 1000), alpha: 0),
            entry(4, frame: CGRect(x: 0, y: 0, width: 800, height: 800)),
        ]
        #expect(DragTargeting.windowUnder(CGPoint(x: 10, y: 10), in: entries, excludingPID: ownPID)?.windowID == 4)
    }

    @Test func ownNormalWindowsAreSkipped() {
        let entries = [
            entry(1, pid: ownPID, frame: CGRect(x: 0, y: 0, width: 500, height: 500)),
            entry(2, frame: CGRect(x: 0, y: 0, width: 800, height: 800)),
        ]
        #expect(DragTargeting.windowUnder(CGPoint(x: 10, y: 10), in: entries, excludingPID: ownPID)?.windowID == 2)
    }
}

@Suite struct DisplayContainingPointTests {
    @Test func displaysAreHalfOpen() {
        let displays = [mainGeometry, sideGeometry]
        #expect(ZoneEngine.display(containing: CGPoint(x: 1799.5, y: 10), among: displays)?.key == "main")
        #expect(ZoneEngine.display(containing: CGPoint(x: 1800, y: 10), among: displays)?.key == "side")
        #expect(ZoneEngine.display(containing: CGPoint(x: 2000, y: 950), among: displays) == nil)
        #expect(ZoneEngine.display(containing: CGPoint(x: -1, y: 10), among: displays) == nil)
    }
}
