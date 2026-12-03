import CoreGraphics
import Foundation
import Testing
@testable import SplittedCore

/// 1800 × 1200 的可用区域，菜单栏占去顶部 30 pt。
private let screen = CGRect(x: 0, y: 30, width: 1800, height: 1200)

private func zone(_ priority: Int, in zones: [Zone]) -> Zone {
    zones.first { $0.priority == priority }!
}

private func frame(_ priority: Int, in zones: [Zone]) -> CGRect {
    ZoneEngine.frame(of: zone(priority, in: zones).rect, in: screen)
}

@Suite struct FrameConversionTests {
    @Test func fullRectFillsVisibleFrame() {
        let rect = NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        #expect(ZoneEngine.frame(of: rect, in: screen) == screen)
    }

    @Test func usesTheDisplayOrigin() {
        let secondary = CGRect(x: -1440, y: -200, width: 1440, height: 875)
        let right = NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 1)
        #expect(ZoneEngine.frame(of: right, in: secondary) == CGRect(x: -720, y: -200, width: 720, height: 875))
    }

    @Test func adjacentZonesShareEdgesWhenTheWidthDoesNotDivideEvenly() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let frames = LayoutTemplate.threeColumns.makeZones()
            .sorted { $0.priority < $1.priority }
            .map { ZoneEngine.frame(of: $0.rect, in: visible) }
        #expect(frames[0].minX == 0)
        #expect(frames[0].maxX == frames[1].minX)
        #expect(frames[1].maxX == frames[2].minX)
        #expect(frames[2].maxX == 1000)
        #expect(frames.allSatisfy { $0.minX.rounded() == $0.minX && $0.width.rounded() == $0.width })
    }

    /// PRD 4.1：把 Dock 从底部移到左侧后，分区仍铺满新的可用区域，比例不变。
    @Test func zonesFollowTheVisibleFrameWhenTheDockMoves() {
        let zones = LayoutTemplate.mainLeftTwoRight.makeZones()
        let dockBottom = CGRect(x: 0, y: 30, width: 1800, height: 1100)
        let dockLeft = CGRect(x: 80, y: 30, width: 1720, height: 1170)
        for visible in [dockBottom, dockLeft] {
            let frames = zones.map { ZoneEngine.frame(of: $0.rect, in: visible) }
            let union = frames.dropFirst().reduce(frames[0]) { $0.union($1) }
            #expect(union == visible)
            let left = ZoneEngine.frame(of: zone(1, in: zones).rect, in: visible)
            #expect(abs(left.width / visible.width - 2.0 / 3) < 0.001)
        }
    }
}

@Suite struct HitTestTests {
    @Test func findsTheZoneUnderTheCursor() {
        let zones = LayoutTemplate.twoColumns.makeZones()
        let hit = ZoneEngine.hitTest(CGPoint(x: 1500, y: 600), zones: zones, visibleFrame: screen)
        #expect(hit?.priority == 2)
    }

    @Test func returnsNilOutsideEveryZone() {
        let zones = [Zone(rect: NormalizedRect(x: 0, y: 0, width: 0.4, height: 1), priority: 1)]
        #expect(ZoneEngine.hitTest(CGPoint(x: 1500, y: 600), zones: zones, visibleFrame: screen) == nil)
        #expect(ZoneEngine.hitTest(CGPoint(x: 100, y: 10), zones: zones, visibleFrame: screen) == nil)
    }

    @Test func prefersTheSmallestOverlappingZone() {
        let whole = Zone(rect: NormalizedRect(x: 0, y: 0, width: 1, height: 1), priority: 1)
        let corner = Zone(rect: NormalizedRect(x: 0, y: 0, width: 0.25, height: 0.25), priority: 2)
        let hit = ZoneEngine.hitTest(CGPoint(x: 100, y: 100), zones: [whole, corner], visibleFrame: screen)
        #expect(hit == corner)
    }

    @Test func prefersHigherPriorityWhenAreasAreEqual() {
        let a = Zone(rect: NormalizedRect(x: 0, y: 0, width: 0.5, height: 1), priority: 2)
        let b = Zone(rect: NormalizedRect(x: 0.25, y: 0, width: 0.5, height: 1), priority: 1)
        let hit = ZoneEngine.hitTest(CGPoint(x: 600, y: 600), zones: [a, b], visibleFrame: screen)
        #expect(hit == b)
    }

    @Test func aSharedEdgeGoesToTheHigherPriorityZone() {
        let zones = LayoutTemplate.twoColumns.makeZones()
        let hit = ZoneEngine.hitTest(CGPoint(x: 900, y: 600), zones: zones, visibleFrame: screen)
        #expect(hit?.priority == 1)
    }

    @Test func includesTheOuterEdgesOfTheVisibleFrame() {
        let zones = LayoutTemplate.quadrants.makeZones()
        #expect(ZoneEngine.hitTest(CGPoint(x: 1800, y: 1230), zones: zones, visibleFrame: screen)?.priority == 4)
    }
}

@Suite struct SpanTests {
    /// PRD 4.3：在“左大右二”里从右上拖到右下，窗口填满整个右侧。
    @Test func rightTopToRightBottomFillsTheRightSide() {
        let zones = LayoutTemplate.mainLeftTwoRight.makeZones()
        let span = ZoneEngine.span(from: zone(2, in: zones), to: zone(3, in: zones), zones: zones, visibleFrame: screen)
        #expect(span.frame == CGRect(x: 1200, y: 30, width: 600, height: 1200))
        #expect(span.zones.map(\.priority) == [2, 3])
    }

    /// PRD 4.3：在四宫格里从左上拖到右下，窗口填满整个屏幕，四个分区都被占用。
    @Test func quadrantsCornerToCornerFillsTheScreen() {
        let zones = LayoutTemplate.quadrants.makeZones()
        let span = ZoneEngine.span(from: zone(1, in: zones), to: zone(4, in: zones), zones: zones, visibleFrame: screen)
        #expect(span.frame == screen)
        #expect(span.zones.map(\.priority) == [1, 2, 3, 4])
    }

    @Test func directionDoesNotMatter() {
        let zones = LayoutTemplate.quadrants.makeZones()
        let forward = ZoneEngine.span(from: zone(1, in: zones), to: zone(4, in: zones), zones: zones, visibleFrame: screen)
        let backward = ZoneEngine.span(from: zone(4, in: zones), to: zone(1, in: zones), zones: zones, visibleFrame: screen)
        #expect(forward == backward)
    }

    /// PRD 4.3：中途松开 Option 回到单分区，相当于起点和终点是同一个分区。
    @Test func sameAnchorAndCurrentIsJustThatZone() {
        let zones = LayoutTemplate.threeColumns.makeZones()
        let span = ZoneEngine.span(from: zone(2, in: zones), to: zone(2, in: zones), zones: zones, visibleFrame: screen)
        #expect(span.frame == frame(2, in: zones))
        #expect(span.zones.map(\.priority) == [2])
    }

    @Test func zonesThatOnlyTouchTheTargetAreNotIncluded() {
        let zones = LayoutTemplate.threeColumns.makeZones()
        let span = ZoneEngine.span(from: zone(1, in: zones), to: zone(2, in: zones), zones: zones, visibleFrame: screen)
        #expect(span.zones.map(\.priority) == [1, 2])
    }

    @Test func partiallyOverlappingZonesAreIncluded() {
        var zones = LayoutTemplate.twoColumns.makeZones()
        let middle = Zone(rect: NormalizedRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), priority: 3)
        zones.append(middle)
        let span = ZoneEngine.span(from: zone(1, in: zones), to: zone(1, in: zones), zones: zones, visibleFrame: screen)
        #expect(span.zones.map(\.priority) == [1, 3])
    }
}

@Suite struct OccupancyTests {
    private let zones = LayoutTemplate.mainLeftTwoRight.makeZones()

    private func snapped(_ priorities: [Int], offset: CGFloat = 0) -> SnappedWindow {
        let target = priorities.map { frame($0, in: zones) }.reduce(frame(priorities[0], in: zones)) { $0.union($1) }
        return SnappedWindow(
            zoneIDs: Set(priorities.map { zone($0, in: zones).id }),
            targetFrame: target,
            actualFrame: target.offsetBy(dx: offset, dy: 0)
        )
    }

    @Test func aWindowAtItsTargetOccupiesItsZone() {
        let occupied = ZoneEngine.occupiedZones(zones: zones, snappedWindows: [snapped([2])])
        #expect(occupied == [zone(2, in: zones).id])
    }

    @Test func toleratesTwoPoints() {
        #expect(ZoneEngine.occupiedZones(zones: zones, snappedWindows: [snapped([2], offset: 2)]).count == 1)
        #expect(ZoneEngine.occupiedZones(zones: zones, snappedWindows: [snapped([2], offset: 3)]).isEmpty)
    }

    @Test func aSpanningWindowOccupiesEveryZoneItCovers() {
        let occupied = ZoneEngine.occupiedZones(zones: zones, snappedWindows: [snapped([2, 3])])
        #expect(occupied == [zone(2, in: zones).id, zone(3, in: zones).id])
    }

    /// 字符网格窗口差几 pt 填不满分区，但只要停在吸附时认可的边框上就算占用。
    @Test func comparesWithTheAcceptedFrameRatherThanTheZoneFrame() {
        let zoneFrame = frame(2, in: zones)
        let accepted = CGRect(origin: zoneFrame.origin, size: CGSize(width: zoneFrame.width - 7, height: zoneFrame.height - 11))
        let window = SnappedWindow(zoneIDs: [zone(2, in: zones).id], targetFrame: accepted, actualFrame: accepted)
        #expect(ZoneEngine.occupiedZones(zones: zones, snappedWindows: [window]) == [zone(2, in: zones).id])
    }

    @Test func ignoresZonesThatAreNoLongerInTheLayout() {
        let window = SnappedWindow(zoneIDs: [UUID()], targetFrame: screen, actualFrame: screen)
        #expect(ZoneEngine.occupiedZones(zones: zones, snappedWindows: [window]).isEmpty)
    }
}

@Suite struct NewWindowPlacementTests {
    private let zones = LayoutTemplate.mainLeftTwoRight.makeZones()

    private func window(in priority: Int) -> SnappedWindow {
        let target = frame(priority, in: zones)
        return SnappedWindow(zoneIDs: [zone(priority, in: zones).id], targetFrame: target, actualFrame: target)
    }

    private func next(after windows: [SnappedWindow]) -> Int? {
        let occupied = ZoneEngine.occupiedZones(zones: zones, snappedWindows: windows)
        return ZoneEngine.zoneForNewWindow(zones: zones, occupied: occupied)?.priority
    }

    /// PRD 4.4 的验收场景：左 = 1，右上 = 2，右下 = 3。
    @Test func fillsByPriorityThenStacksOnTheFirstZone() {
        let safari = window(in: 1)
        let terminal = window(in: 2)
        let notes = window(in: 3)
        #expect(next(after: []) == 1)
        #expect(next(after: [safari]) == 2)
        #expect(next(after: [safari, terminal]) == 3)
        #expect(next(after: [safari, terminal, notes]) == 1)
        let fourth = window(in: 1)
        #expect(next(after: [safari, notes, fourth]) == 2)
    }

    /// PRD 4.5：最小化右上分区的窗口后（调用方不再传入它），新窗口落进右上。
    @Test func aMinimizedWindowFreesItsZone() {
        #expect(next(after: [window(in: 1), window(in: 3)]) == 2)
    }

    /// PRD 4.5：把左侧窗口拖到屏幕中间不吸附，再开新窗口，新窗口落进左侧。
    @Test func aWindowDraggedAwayFreesItsZone() {
        var left = window(in: 1)
        left.actualFrame = left.actualFrame.offsetBy(dx: 300, dy: 200)
        #expect(next(after: [left, window(in: 2), window(in: 3)]) == 1)
    }

    @Test func usesPriorityRatherThanArrayOrder() {
        let reversed = Array(zones.reversed())
        #expect(ZoneEngine.zoneForNewWindow(zones: reversed, occupied: [])?.priority == 1)
    }

    @Test func noZonesMeansNoTarget() {
        #expect(ZoneEngine.zoneForNewWindow(zones: [], occupied: []) == nil)
    }
}

@Suite struct SnapMatchingTests {
    private let zones = LayoutTemplate.mainLeftTwoRight.makeZones()

    /// PRD 4.5：Splitted 启动时，原本吸附好的窗口仍被认作占用。
    @Test func recognizesAWindowInASingleZone() {
        let match = ZoneEngine.snapMatching(frame(2, in: zones).insetBy(dx: 1, dy: 1), zones: zones, visibleFrame: screen)
        #expect(match?.zones.map(\.priority) == [2])
        #expect(match?.frame == frame(2, in: zones))
    }

    @Test func recognizesASpanningWindow() {
        let rightSide = frame(2, in: zones).union(frame(3, in: zones))
        let match = ZoneEngine.snapMatching(rightSide, zones: zones, visibleFrame: screen)
        #expect(match?.zones.map(\.priority) == [2, 3])
    }

    @Test func ignoresWindowsMoreThanTwoPointsOff() {
        let off = frame(2, in: zones).offsetBy(dx: 3, dy: 0)
        #expect(ZoneEngine.snapMatching(off, zones: zones, visibleFrame: screen) == nil)
    }

    @Test func prefersASingleZoneOverASpanWithTheSameFrame() {
        let whole = Zone(rect: NormalizedRect(x: 0, y: 0, width: 1, height: 1), priority: 5)
        let all = LayoutTemplate.quadrants.makeZones() + [whole]
        let match = ZoneEngine.snapMatching(screen, zones: all, visibleFrame: screen)
        #expect(match?.zones == [whole])
    }
}

@Suite struct FittedFrameTests {
    private let target = CGRect(x: 1200, y: 30, width: 600, height: 600)

    @Test func resizableWindowsAlignToTheTopLeftEvenWhenTheyOverflow() {
        let fitted = ZoneEngine.fittedFrame(
            windowSize: CGSize(width: 800, height: 500), isResizable: true, target: target, visibleFrame: screen
        )
        #expect(fitted == CGRect(x: 1200, y: 30, width: 800, height: 500))
    }

    @Test func fixedSizeWindowsAreCentered() {
        let fitted = ZoneEngine.fittedFrame(
            windowSize: CGSize(width: 400, height: 300), isResizable: false, target: target, visibleFrame: screen
        )
        #expect(fitted == CGRect(x: 1300, y: 180, width: 400, height: 300))
    }

    @Test func fixedSizeWindowsStayInsideTheVisibleFrame() {
        let fitted = ZoneEngine.fittedFrame(
            windowSize: CGSize(width: 800, height: 700), isResizable: false, target: target, visibleFrame: screen
        )
        #expect(fitted == CGRect(x: 1000, y: 30, width: 800, height: 700))
    }

    @Test func fixedSizeWindowsLargerThanTheScreenStickToTheTopLeft() {
        let fitted = ZoneEngine.fittedFrame(
            windowSize: CGSize(width: 2000, height: 1300), isResizable: false, target: target, visibleFrame: screen
        )
        #expect(fitted.origin == CGPoint(x: 0, y: 30))
    }
}

@Suite struct DisplayTests {
    private let primary = DisplayGeometry(
        key: "primary",
        frame: CGRect(x: 0, y: 0, width: 1800, height: 1230),
        visibleFrame: screen
    )
    private let left = DisplayGeometry(
        key: "left",
        frame: CGRect(x: -1440, y: -200, width: 1440, height: 900),
        visibleFrame: CGRect(x: -1440, y: -175, width: 1440, height: 875)
    )

    /// PRD 4.4：窗口出现在哪台显示器以窗口中心点判断。
    @Test func usesTheWindowCenter() {
        let straddling = CGRect(x: -900, y: 100, width: 1000, height: 400)
        #expect(ZoneEngine.display(for: straddling, among: [primary, left])?.key == "left")
        let mostlyPrimary = CGRect(x: -300, y: 100, width: 1000, height: 400)
        #expect(ZoneEngine.display(for: mostlyPrimary, among: [primary, left])?.key == "primary")
    }

    @Test func aCenterOnTheBorderBelongsToTheDisplayOnTheRight() {
        let centered = CGRect(x: -200, y: 100, width: 400, height: 400)
        #expect(ZoneEngine.display(for: centered, among: [left, primary])?.key == "primary")
    }

    @Test func aCenterOffEveryDisplayHasNoDisplay() {
        let offscreen = CGRect(x: 3000, y: 100, width: 400, height: 400)
        #expect(ZoneEngine.display(for: offscreen, among: [primary, left]) == nil)
    }

    @Test func displayKeyPrefersTheUUID() {
        #expect(DisplayKey.make(uuid: "37D8832A-2D66-02CA-B9F7-8F30A301B230", size: CGSize(width: 1, height: 1))
            == "37D8832A-2D66-02CA-B9F7-8F30A301B230")
        #expect(DisplayKey.make(uuid: nil, size: CGSize(width: 2560, height: 1440)) == "size:2560x1440")
        #expect(DisplayKey.make(uuid: "", size: CGSize(width: 1512, height: 982)) == "size:1512x982")
    }
}

@Suite struct ScreenCoordinatesTests {
    private let primaryHeight: CGFloat = 900

    @Test func primaryDisplayMapsOntoItself() {
        let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(ScreenCoordinates.flip(primary, primaryDisplayHeight: primaryHeight) == primary)
    }

    @Test func aDisplayAboveThePrimaryHasNegativeGlobalY() {
        let above = CGRect(x: 0, y: 900, width: 1920, height: 1080)
        #expect(ScreenCoordinates.flip(above, primaryDisplayHeight: primaryHeight)
            == CGRect(x: 0, y: -1080, width: 1920, height: 1080))
    }

    @Test func aDisplayBelowThePrimaryStartsAtItsBottomEdge() {
        let below = CGRect(x: -200, y: -1080, width: 1920, height: 1080)
        #expect(ScreenCoordinates.flip(below, primaryDisplayHeight: primaryHeight)
            == CGRect(x: -200, y: 900, width: 1920, height: 1080))
    }

    @Test func aMenuBarAndBottomDockShrinkTheVisibleFrameFromBothEnds() {
        // AppKit 坐标下 Dock 在底部 70 pt，菜单栏在顶部 25 pt。
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 805)
        #expect(ScreenCoordinates.flip(visible, primaryDisplayHeight: primaryHeight)
            == CGRect(x: 0, y: 25, width: 1440, height: 805))
    }

    @Test func flippingTwiceRoundTrips() {
        let rect = CGRect(x: 1440, y: -300, width: 2560, height: 1440)
        let point = CGPoint(x: 37, y: 1200)
        #expect(ScreenCoordinates.flip(ScreenCoordinates.flip(rect, primaryDisplayHeight: 982), primaryDisplayHeight: 982) == rect)
        #expect(ScreenCoordinates.flip(ScreenCoordinates.flip(point, primaryDisplayHeight: 982), primaryDisplayHeight: 982) == point)
        #expect(ScreenCoordinates.flip(point, primaryDisplayHeight: 982) == CGPoint(x: 37, y: -218))
    }
}
