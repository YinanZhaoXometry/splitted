import CoreGraphics
import Foundation

/// 诊断日志的一行（架构 7.8）：时间、级别、事件类型，之后是按顺序排列的 `键=值`。
public enum DiagnosticLine {
    public enum Level: String, Sendable {
        case debug, info, notice, warning, error
    }

    public static func format(
        date: Date,
        level: Level,
        event: String,
        fields: [(key: String, value: String)],
        timeZone: TimeZone = .current
    ) -> String {
        let style = Date.ISO8601FormatStyle(
            timeSeparator: .colon,
            timeZoneSeparator: .colon,
            includingFractionalSeconds: true,
            timeZone: timeZone
        )
        var parts = [date.formatted(style), level.rawValue.uppercased(), event]
        parts += fields.map { "\($0.key)=\(quoted($0.value))" }
        return parts.joined(separator: " ")
    }

    /// 含空格、引号、等号或换行的值加双引号，保证每条日志只占一行，也能按空格切分。
    static func quoted(_ value: String) -> String {
        guard value.isEmpty || value.contains(where: { $0 == " " || $0 == "\"" || $0 == "=" || $0.isNewline }) else {
            return value
        }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }

    /// 边框写成 `x,y,宽x高`，取整到 0.1 pt。
    public static func describe(_ rect: CGRect) -> String {
        func number(_ value: CGFloat) -> String {
            let rounded = (value * 10).rounded() / 10
            return rounded == rounded.rounded() ? String(Int(rounded)) : String(Double(rounded))
        }
        return "\(number(rect.minX)),\(number(rect.minY)),\(number(rect.width))x\(number(rect.height))"
    }
}

/// 追加写入的日志文件，超过 maxBytes 就轮转：`splitted.log` → `splitted.1.log` → `splitted.2.log`，
/// 连同当前文件一共保留 keptFiles 份。写入在内部的串行队列上进行，可以从任何线程调用。
public final class RotatingLogFile: @unchecked Sendable {
    public let url: URL
    public let maxBytes: Int
    public let keptFiles: Int

    private let queue = DispatchQueue(label: "io.github.yinanzhaoxometry.splitted.logfile")
    // 以下状态只在 queue 上访问。
    private var handle: FileHandle?
    private var size = 0

    public init(url: URL, maxBytes: Int = 5 * 1024 * 1024, keptFiles: Int = 3) {
        precondition(keptFiles >= 1)
        self.url = url
        self.maxBytes = maxBytes
        self.keptFiles = keptFiles
    }

    deinit {
        try? handle?.close()
    }

    /// 第 index 份旧文件，1 是最近的一份。
    public func archiveURL(_ index: Int) -> URL {
        let base = url.deletingPathExtension()
        return base.appendingPathExtension("\(index)").appendingPathExtension(url.pathExtension)
    }

    public func append(_ line: String) {
        let data = Data((line + "\n").utf8)
        queue.async { self.write(data) }
    }

    /// 等待已提交的写入全部完成。
    public func flush() {
        queue.sync {}
    }

    private func write(_ data: Data) {
        if handle == nil { open() }
        if size > 0, size + data.count > maxBytes {
            rotate()
        }
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
            size += data.count
        } catch {
            // 磁盘满或文件被删时丢掉这一条；下次写入重新打开。
            try? handle.close()
            self.handle = nil
        }
    }

    private func open() {
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: url.path) {
            manager.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        size = Int((try? handle.seekToEnd()) ?? 0)
        self.handle = handle
    }

    private func rotate() {
        try? handle?.close()
        handle = nil
        let manager = FileManager.default
        if keptFiles > 1 {
            try? manager.removeItem(at: archiveURL(keptFiles - 1))
            for index in stride(from: keptFiles - 2, through: 1, by: -1) {
                try? manager.moveItem(at: archiveURL(index), to: archiveURL(index + 1))
            }
            try? manager.moveItem(at: url, to: archiveURL(1))
        } else {
            try? manager.removeItem(at: url)
        }
        open()
    }
}
