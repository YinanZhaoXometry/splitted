import CoreGraphics
import Foundation
import Testing
@testable import SplittedCore

private let bounds = CGSize(width: 1800, height: 1200)

private func zones(_ count: Int) -> [Zone] {
    (1...count).map { Zone(rect: NormalizedRect(x: Double($0 - 1) / Double(count), y: 0, width: 1 / Double(count), height: 1), priority: $0) }
}

@Suite struct PriorityEditingTests {
    @Test func aNewZoneGetsTheNextPriority() {
        let added = LayoutEditing.adding(NormalizedRect(x: 0, y: 0, width: 0.2, height: 0.2), to: zones(3))
        #expect(added?.last?.priority == 4)
        #expect(LayoutEditing.adding(NormalizedRect(x: 0, y: 0, width: 1, height: 1), to: [])?.first?.priority == 1)
    }

    @Test func refusesASeventeenthZone() {
        #expect(LayoutEditing.adding(NormalizedRect(x: 0, y: 0, width: 0.1, height: 0.1), to: zones(15))?.count == 16)
        #expect(LayoutEditing.adding(NormalizedRect(x: 0, y: 0, width: 0.1, height: 0.1), to: zones(16)) == nil)
    }

    /// PRD 4.1：删除优先级为 2 的分区后，原来的 3、4 自动变成 2、3。
    @Test func deletingRenumbersTheRest() {
        let original = zones(4)
        let result = LayoutEditing.removing(original[1].id, from: original)
        #expect(result.map(\.id) == [original[0].id, original[2].id, original[3].id])
        #expect(result.map(\.priority) == [1, 2, 3])
    }

    @Test func choosingAPrioritySwapsWithItsHolder() {
        let original = zones(4)
        let result = LayoutEditing.setting(priority: 1, of: original[2].id, in: original)
        #expect(result.map(\.priority) == [3, 2, 1, 4])
    }

    @Test func choosingAnInvalidPriorityChangesNothing() {
        let original = zones(3)
        #expect(LayoutEditing.setting(priority: 4, of: original[0].id, in: original) == original)
        #expect(LayoutEditing.setting(priority: 0, of: original[0].id, in: original) == original)
        #expect(LayoutEditing.setting(priority: 2, of: UUID(), in: original) == original)
    }

    @Test func makingHighestShiftsTheOthersDown() {
        let original = zones(4)
        let result = LayoutEditing.makingHighest(original[2].id, in: original)
        #expect(result.map(\.priority) == [2, 3, 1, 4])
    }

    @Test func makingLowestShiftsTheOthersUp() {
        let original = zones(4)
        let result = LayoutEditing.makingLowest(original[1].id, in: original)
        #expect(result.map(\.priority) == [1, 4, 2, 3])
    }

    @Test func renumberingClosesGapsAndBreaksTiesByOrder() {
        var original = zones(4)
        original[0].priority = 7
        original[1].priority = 3
        original[2].priority = 3
        original[3].priority = 10
        #expect(LayoutEditing.renumbered(original).map(\.priority) == [3, 1, 2, 4])
    }

    @Test func repairDropsInvalidZonesAndClampsTheRest() {
        let tooWide = Zone(rect: NormalizedRect(x: 0.5, y: -0.2, width: 1.5, height: 0.5), priority: 4)
        let empty = Zone(rect: NormalizedRect(x: 0, y: 0, width: 0, height: 0.5), priority: 1)
        let broken = Zone(rect: NormalizedRect(x: .nan, y: 0, width: 0.5, height: 0.5), priority: 2)
        let fine = Zone(rect: NormalizedRect(x: 0.8, y: 0.8, width: 0.4, height: 0.4), priority: 9)
        let repaired = LayoutEditing.repaired([tooWide, empty, broken, fine])
        #expect(repaired.map(\.id) == [tooWide.id, fine.id])
        #expect(repaired.map(\.priority) == [1, 2])
        #expect(repaired[0].rect == NormalizedRect(x: 0, y: 0, width: 1, height: 0.5))
        #expect(abs(repaired[1].rect.x - 0.6) < 1e-9 && abs(repaired[1].rect.y - 0.6) < 1e-9)
    }

    @Test func repairKeepsTheSixteenHighestPriorityZones() {
        let twenty = zones(20)
        let repaired = LayoutEditing.repaired(twenty.reversed())
        #expect(repaired.count == 16)
        #expect(Set(repaired.map(\.priority)) == Set(1...16))
        #expect(Set(repaired.map(\.id)) == Set(twenty.prefix(16).map(\.id)))
    }
}

@Suite struct GeometryEditingTests {
    private let other = CGRect(x: 600, y: 0, width: 600, height: 600)

    @Test func convertsBetweenNormalizedAndEditingCoordinates() {
        let normalized = NormalizedRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25)
        let editing = LayoutEditing.editingRect(normalized, in: bounds)
        #expect(editing == CGRect(x: 450, y: 600, width: 900, height: 300))
        #expect(LayoutEditing.normalizedRect(editing, in: bounds) == normalized)
    }

    @Test func movingStaysInsideTheVisibleArea() {
        let rect = CGRect(x: 1500, y: 1000, width: 200, height: 150)
        let result = LayoutEditing.moving(rect, by: CGSize(width: 500, height: 500), others: [], in: bounds, snaps: false)
        #expect(result.rect == CGRect(x: 1600, y: 1050, width: 200, height: 150))
    }

    @Test func movingSnapsToAnotherZoneEdgeWithinEightPoints() {
        let rect = CGRect(x: 1300, y: 300, width: 200, height: 200)
        let result = LayoutEditing.moving(rect, by: CGSize(width: -93, height: 0), others: [other], in: bounds)
        #expect(result.rect.minX == 1200)
        #expect(result.verticalGuides == [1200])
    }

    @Test func movingDoesNotSnapBeyondEightPoints() {
        let rect = CGRect(x: 1300, y: 300, width: 200, height: 200)
        let result = LayoutEditing.moving(rect, by: CGSize(width: -91, height: 0), others: [other], in: bounds)
        #expect(result.rect.minX == 1209)
        #expect(result.verticalGuides.isEmpty)
    }

    @Test func movingSnapsToTheCenterLine() {
        let rect = CGRect(x: 100, y: 300, width: 200, height: 200)
        let result = LayoutEditing.moving(rect, by: CGSize(width: 595, height: 0), others: [], in: bounds)
        #expect(result.rect.maxX == 900)
        #expect(result.verticalGuides == [900])
    }

    /// PRD 4.1：拖动时按住 Command，本次拖动不自动对齐。
    @Test func holdingCommandDisablesSnapping() {
        let rect = CGRect(x: 1300, y: 300, width: 200, height: 200)
        let result = LayoutEditing.moving(rect, by: CGSize(width: -95, height: 0), others: [other], in: bounds, snaps: false)
        #expect(result.rect.minX == 1205)
        #expect(result.verticalGuides.isEmpty && result.horizontalGuides.isEmpty)
    }

    @Test func resizingStopsAtTheMinimumSize() {
        let rect = CGRect(x: 300, y: 300, width: 400, height: 400)
        let result = LayoutEditing.resizing(rect, handle: .bottomRight, to: CGPoint(x: 310, y: 320), others: [], in: bounds)
        #expect(result.rect == CGRect(x: 300, y: 300, width: 100, height: 100))
        let fromLeft = LayoutEditing.resizing(rect, handle: .left, to: CGPoint(x: 900, y: 0), others: [], in: bounds)
        #expect(fromLeft.rect == CGRect(x: 600, y: 300, width: 100, height: 400))
    }

    @Test func resizingStopsAtTheVisibleArea() {
        let rect = CGRect(x: 300, y: 300, width: 400, height: 400)
        let result = LayoutEditing.resizing(rect, handle: .topLeft, to: CGPoint(x: -50, y: -80), others: [], in: bounds)
        #expect(result.rect == CGRect(x: 0, y: 0, width: 700, height: 700))
    }

    @Test func resizingSnapsOnlyTheDraggedEdges() {
        let rect = CGRect(x: 0, y: 700, width: 400, height: 300)
        let result = LayoutEditing.resizing(rect, handle: .right, to: CGPoint(x: 595, y: 0), others: [other], in: bounds)
        #expect(result.rect == CGRect(x: 0, y: 700, width: 600, height: 300))
        #expect(result.verticalGuides == [600])
        #expect(result.horizontalGuides.isEmpty)
    }

    @Test func creatingFollowsTheDrag() {
        let result = LayoutEditing.creating(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 700, y: 520), others: [], in: bounds)
        #expect(result.rect == CGRect(x: 300, y: 300, width: 400, height: 220))
    }

    @Test func creatingWorksInEveryDirection() {
        let result = LayoutEditing.creating(from: CGPoint(x: 700, y: 520), to: CGPoint(x: 300, y: 300), others: [], in: bounds)
        #expect(result.rect == CGRect(x: 300, y: 300, width: 400, height: 220))
    }

    @Test func aTinyDragCreatesAMinimumSizedZone() {
        let result = LayoutEditing.creating(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 280, y: 310), others: [], in: bounds)
        #expect(result.rect == CGRect(x: 200, y: 300, width: 100, height: 100))
    }

    @Test func creatingNearTheEdgeShiftsInward() {
        let result = LayoutEditing.creating(from: CGPoint(x: 1770, y: 1180), to: CGPoint(x: 1790, y: 1190), others: [], in: bounds, snaps: false)
        #expect(result.rect == CGRect(x: 1700, y: 1100, width: 100, height: 100))
    }

    @Test func creatingSnapsBothCornersToNearbyEdges() {
        let result = LayoutEditing.creating(from: CGPoint(x: 5, y: 4), to: CGPoint(x: 897, y: 594), others: [other], in: bounds)
        #expect(result.rect == CGRect(x: 0, y: 0, width: 900, height: 600))
        #expect(result.verticalGuides == [0, 900])
        #expect(result.horizontalGuides == [0, 600])
    }
}

@Suite struct LayoutTemplateTests {
    @Test(arguments: LayoutTemplate.allCases)
    func templatesTileTheWholeAreaWithContiguousPriorities(template: LayoutTemplate) {
        let zones = template.makeZones()
        #expect(zones.map(\.priority) == Array(1...zones.count))
        #expect(Set(zones.map(\.id)).count == zones.count)
        let area = zones.reduce(0) { $0 + $1.rect.width * $1.rect.height }
        #expect(abs(area - 1) < 1e-9)
        let frames = zones.map { LayoutEditing.editingRect($0.rect, in: bounds) }
        for (i, a) in frames.enumerated() {
            #expect(a.minX >= 0 && a.minY >= 0 && a.maxX <= bounds.width && a.maxY <= bounds.height)
            for b in frames[(i + 1)...] {
                #expect(!a.overlapsWithArea(b))
            }
        }
    }

    /// PRD 4.4 的验收布局：左 = 1，右上 = 2，右下 = 3。
    @Test func mainLeftTwoRightPriorities() {
        let zones = LayoutTemplate.mainLeftTwoRight.makeZones()
        let frames = zones.map { LayoutEditing.editingRect($0.rect, in: bounds) }
        #expect(frames == [
            CGRect(x: 0, y: 0, width: 1200, height: 1200),
            CGRect(x: 1200, y: 0, width: 600, height: 600),
            CGRect(x: 1200, y: 600, width: 600, height: 600),
        ])
    }

    @Test func templateZoneCounts() {
        #expect(LayoutTemplate.allCases.map { $0.makeZones().count } == [2, 3, 3, 4])
    }
}
