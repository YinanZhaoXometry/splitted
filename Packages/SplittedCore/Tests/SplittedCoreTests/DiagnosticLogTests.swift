import CoreGraphics
import Foundation
import Testing
@testable import SplittedCore

@Suite struct DiagnosticLineTests {
    private let date = Date(timeIntervalSince1970: 1_796_312_465.125)
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

    @Test func putsTimeLevelAndEventFirstThenFieldsInOrder() {
        let line = DiagnosticLine.format(
            date: date,
            level: .warning,
            event: "observer.attempt",
            fields: [("bundle", "com.apple.Safari"), ("pid", "812"), ("axError", "-25204")],
            timeZone: shanghai
        )
        #expect(line == "2026-12-03T23:41:05.125+08:00 WARNING observer.attempt bundle=com.apple.Safari pid=812 axError=-25204")
    }

    @Test func quotesValuesThatWouldBreakTheLine() {
        #expect(DiagnosticLine.quoted("plain") == "plain")
        #expect(DiagnosticLine.quoted("") == "\"\"")
        #expect(DiagnosticLine.quoted("two words") == "\"two words\"")
        #expect(DiagnosticLine.quoted("a=b") == "\"a=b\"")
        #expect(DiagnosticLine.quoted("say \"hi\"") == "\"say \\\"hi\\\"\"")
        #expect(DiagnosticLine.quoted("line\nbreak") == "\"line\\nbreak\"")
    }

    @Test func describesFramesCompactly() {
        #expect(DiagnosticLine.describe(CGRect(x: 0, y: 25, width: 1280, height: 775)) == "0,25,1280x775")
        #expect(DiagnosticLine.describe(CGRect(x: -1440, y: 12.34, width: 720.5, height: 900)) == "-1440,12.3,720.5x900")
    }
}

@Suite struct RotatingLogFileTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RotatingLogFileTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func read(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    @Test func createsTheDirectoryAndAppendsLines() throws {
        let directory = try temporaryDirectory()
        let file = RotatingLogFile(url: directory.appendingPathComponent("Logs/splitted.log"))
        file.append("first")
        file.append("second")
        file.flush()
        #expect(read(file.url) == "first\nsecond\n")
    }

    @Test func appendsToAnExistingFile() throws {
        let directory = try temporaryDirectory()
        let url = directory.appendingPathComponent("splitted.log")
        try Data("old\n".utf8).write(to: url)
        let file = RotatingLogFile(url: url)
        file.append("new")
        file.flush()
        #expect(read(url) == "old\nnew\n")
    }

    @Test func namesArchivesBeforeTheExtension() throws {
        let file = RotatingLogFile(url: URL(fileURLWithPath: "/tmp/Logs/splitted.log"))
        #expect(file.archiveURL(1).lastPathComponent == "splitted.1.log")
        #expect(file.archiveURL(2).lastPathComponent == "splitted.2.log")
    }

    @Test func rotatesWhenFullAndKeepsThreeFiles() throws {
        let directory = try temporaryDirectory()
        // 每行 6 字节（含换行），上限 12 字节：每个文件放两行。
        let file = RotatingLogFile(url: directory.appendingPathComponent("splitted.log"), maxBytes: 12, keptFiles: 3)
        for index in 1...7 {
            file.append("line\(index)")
        }
        file.flush()
        #expect(read(file.url) == "line7\n")
        #expect(read(file.archiveURL(1)) == "line5\nline6\n")
        #expect(read(file.archiveURL(2)) == "line3\nline4\n")
        #expect(!FileManager.default.fileExists(atPath: file.archiveURL(3).path))
    }

    @Test func writesALineLongerThanTheLimitIntoAFreshFile() throws {
        let directory = try temporaryDirectory()
        let file = RotatingLogFile(url: directory.appendingPathComponent("splitted.log"), maxBytes: 4, keptFiles: 2)
        file.append("long line")
        file.append("next")
        file.flush()
        #expect(read(file.url) == "next\n")
        #expect(read(file.archiveURL(1)) == "long line\n")
    }
}
