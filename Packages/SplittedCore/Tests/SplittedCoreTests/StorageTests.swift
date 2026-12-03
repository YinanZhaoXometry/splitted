import Foundation
import Testing
@testable import SplittedCore

/// 只在测试里用的第 3 版文档：第 1 版字段叫 name，第 2 版改叫 title，第 3 版加了 tags。
private struct NoteDocument: VersionedDocument, Equatable {
    static let currentSchemaVersion = 3
    static let defaultValue = NoteDocument(schemaVersion: 3, title: "Untitled", tags: [])
    static let migrations: [Int: SchemaMigration] = [
        1: { object in
            let name = object.removeValue(forKey: "name")
            object["title"] = name
        },
        2: { object in
            object["tags"] = [String]()
        },
    ]

    var schemaVersion: Int
    var title: String
    var tags: [String]
}

private func json(_ text: String) -> Data { Data(text.utf8) }

@Suite struct SchemaMigrationTests {
    @Test func migratesStepByStepToTheCurrentVersion() throws {
        let decoded = try DocumentCodec.decode(NoteDocument.self, from: json(#"{"schemaVersion": 1, "name": "Plan"}"#))
        #expect(decoded == NoteDocument(schemaVersion: 3, title: "Plan", tags: []))
    }

    @Test func startsFromTheMiddleVersion() throws {
        let decoded = try DocumentCodec.decode(NoteDocument.self, from: json(#"{"schemaVersion": 2, "title": "Plan"}"#))
        #expect(decoded == NoteDocument(schemaVersion: 3, title: "Plan", tags: []))
    }

    @Test func leavesTheCurrentVersionAlone() throws {
        let data = json(#"{"schemaVersion": 3, "title": "Plan", "tags": ["a"]}"#)
        #expect(try DocumentCodec.migrate(data, to: 3, using: NoteDocument.migrations) == data)
    }

    @Test func rejectsFilesFromANewerVersion() {
        #expect(throws: DocumentError.unsupportedSchemaVersion(4)) {
            try DocumentCodec.decode(NoteDocument.self, from: json(#"{"schemaVersion": 4, "title": "Plan", "tags": []}"#))
        }
        #expect(throws: DocumentError.unsupportedSchemaVersion(0)) {
            try DocumentCodec.decode(NoteDocument.self, from: json(#"{"schemaVersion": 0}"#))
        }
    }

    @Test func rejectsFilesWithoutAVersion() {
        #expect(throws: DocumentError.missingSchemaVersion) {
            try DocumentCodec.decode(NoteDocument.self, from: json(#"{"title": "Plan"}"#))
        }
        #expect(throws: DocumentError.missingSchemaVersion) {
            try DocumentCodec.decode(NoteDocument.self, from: json(#"{"schemaVersion": "1"}"#))
        }
    }

    @Test func rejectsNonObjects() {
        #expect(throws: DocumentError.notAnObject) {
            try DocumentCodec.decode(NoteDocument.self, from: json("[1, 2]"))
        }
    }

    @Test func reportsAMissingStep() {
        #expect(throws: DocumentError.missingMigration(from: 2)) {
            try DocumentCodec.migrate(json(#"{"schemaVersion": 2}"#), to: 3, using: [1: { _ in }])
        }
    }
}

@Suite struct SettingsFileTests {
    @Test func defaults() {
        let settings = SettingsFile.defaultValue
        #expect(settings.schemaVersion == 1)
        #expect(!settings.paused)
        #expect(settings.autoPlaceEnabled)
        #expect(settings.launchAtLogin)
        #expect(settings.excludedBundleIDs.isEmpty)
        #expect(settings.highlightColorHex == nil)
        #expect(!settings.verboseLogging)
    }

    @Test func missingFieldsFallBackToDefaults() throws {
        let decoded = try DocumentCodec.decode(SettingsFile.self, from: json(#"{"schemaVersion": 1, "paused": true}"#))
        var expected = SettingsFile.defaultValue
        expected.paused = true
        #expect(decoded == expected)
    }

    @Test func roundTrips() throws {
        let settings = SettingsFile(
            paused: true,
            autoPlaceEnabled: false,
            launchAtLogin: false,
            excludedBundleIDs: ["com.apple.Terminal"],
            overlayOpacity: 0.5,
            highlightColorHex: "#FF8800",
            verboseLogging: true
        )
        #expect(try DocumentCodec.decode(SettingsFile.self, from: DocumentCodec.encode(settings)) == settings)
    }
}

@Suite struct LayoutsFileLookupTests {
    private let layout = Layout(name: "Two Columns", zones: LayoutTemplate.twoColumns.makeZones())

    @Test func setsReplacesAndRemovesLayoutsByDisplayKey() {
        var file = LayoutsFile.defaultValue
        file.setLayout(layout, forDisplayKey: "A")
        #expect(file.layout(forDisplayKey: "A") == layout)
        #expect(file.layout(forDisplayKey: "B") == nil)

        var renamed = layout
        renamed.name = "Renamed"
        file.setLayout(renamed, forDisplayKey: "A")
        #expect(file.displays.count == 1)
        #expect(file.layout(forDisplayKey: "A")?.name == "Renamed")

        file.setLayout(nil, forDisplayKey: "A")
        #expect(file.displays.isEmpty)
    }
}

@Suite struct JSONFileStoreTests {
    private let directory: URL
    private let store: JSONFileStore<LayoutsFile>
    private let first = LayoutsFile(displays: [
        DisplayLayout(displayKey: "A", layout: Layout(name: "First", zones: LayoutTemplate.twoColumns.makeZones())),
    ])
    private let second = LayoutsFile(displays: [
        DisplayLayout(displayKey: "A", layout: Layout(name: "Second", zones: LayoutTemplate.quadrants.makeZones())),
    ])

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplittedCoreTests-\(UUID().uuidString)", isDirectory: true)
        store = JSONFileStore(url: directory.appendingPathComponent("Splitted/layouts.json"))
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func aMissingFileIsTheDefaultWithoutProblems() {
        defer { cleanUp() }
        let result = store.load()
        #expect(result.document == .defaultValue)
        #expect(result.source == .defaultValue)
        #expect(result.problems.isEmpty)
    }

    @Test func savesAndLoadsAndCreatesTheDirectory() throws {
        defer { cleanUp() }
        try store.save(first)
        let result = store.load()
        #expect(result.document == first)
        #expect(result.source == .primary)
        #expect(!FileManager.default.fileExists(atPath: store.backupURL.path))
    }

    @Test func keepsThePreviousVersionAsBackup() throws {
        defer { cleanUp() }
        try store.save(first)
        try store.save(second)
        #expect(store.load().document == second)
        let backup = try DocumentCodec.decode(LayoutsFile.self, from: Data(contentsOf: store.backupURL))
        #expect(backup == first)
        #expect(store.backupURL.lastPathComponent == "layouts.json.bak")
    }

    @Test func fallsBackToTheBackupWhenThePrimaryIsCorrupt() throws {
        defer { cleanUp() }
        try store.save(first)
        try store.save(second)
        try Data("{ not json".utf8).write(to: store.url)
        let result = store.load()
        #expect(result.document == first)
        #expect(result.source == .backup)
        #expect(result.problems.count == 1)
        #expect(result.problems[0].hasPrefix("layouts.json:"))
    }

    @Test func fallsBackToTheDefaultWhenBothAreUnreadable() throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: store.url)
        try Data(#"{"schemaVersion": 99, "displays": []}"#.utf8).write(to: store.backupURL)
        let result = store.load()
        #expect(result.document == .defaultValue)
        #expect(result.source == .defaultValue)
        #expect(result.problems.count == 2)
    }

    @Test func savingOverACorruptFileKeepsTheGoodBackup() throws {
        defer { cleanUp() }
        try store.save(first)
        try store.save(second)
        try Data("{ not json".utf8).write(to: store.url)
        let third = LayoutsFile(displays: [])
        try store.save(third)
        #expect(store.load().document == third)
        #expect(try DocumentCodec.decode(LayoutsFile.self, from: Data(contentsOf: store.backupURL)) == first)
    }

    @Test func writesReadableSortedJSON() throws {
        defer { cleanUp() }
        try store.save(LayoutsFile(displays: []))
        let text = try String(contentsOf: store.url, encoding: .utf8)
        let displays = try #require(text.range(of: "\n  \"displays\""))
        let version = try #require(text.range(of: "\n  \"schemaVersion\" : 1"))
        #expect(displays.lowerBound < version.lowerBound)
    }
}
