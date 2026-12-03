import Foundation
import Testing
@testable import SplittedCore

@Suite struct LayoutsFileTests {
    private static let leftZoneID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private static let rightZoneID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    private static let layoutID = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!

    private static let twoColumns = LayoutsFile(displays: [
        DisplayLayout(
            displayKey: "size:2560x1440",
            layout: Layout(
                id: layoutID,
                name: "Two Columns",
                zones: [
                    Zone(id: leftZoneID, rect: NormalizedRect(x: 0, y: 0, width: 0.5, height: 1), priority: 1),
                    Zone(id: rightZoneID, rect: NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 1), priority: 2),
                ]
            )
        ),
    ])

    @Test func newFileUsesCurrentSchemaVersion() {
        #expect(LayoutsFile(displays: []).schemaVersion == 1)
    }

    @Test func roundTripsThroughJSON() throws {
        let data = try JSONEncoder().encode(Self.twoColumns)
        let decoded = try JSONDecoder().decode(LayoutsFile.self, from: data)
        #expect(decoded == Self.twoColumns)
    }

    @Test func decodesHandWrittenJSON() throws {
        let json = """
        {
          "schemaVersion": 1,
          "displays": [
            {
              "displayKey": "size:2560x1440",
              "layout": {
                "id": "00000000-0000-0000-0000-0000000000AA",
                "name": "Two Columns",
                "zones": [
                  {
                    "id": "00000000-0000-0000-0000-000000000001",
                    "rect": { "x": 0, "y": 0, "width": 0.5, "height": 1 },
                    "priority": 1
                  },
                  {
                    "id": "00000000-0000-0000-0000-000000000002",
                    "rect": { "x": 0.5, "y": 0, "width": 0.5, "height": 1 },
                    "priority": 2
                  }
                ]
              }
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(LayoutsFile.self, from: Data(json.utf8))
        #expect(decoded == Self.twoColumns)
    }
}
