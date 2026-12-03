import Foundation
import os
import SplittedCore

/// 统一的日志入口（架构 7.8）：同时写系统日志和 `~/Library/Logs/Splitted/splitted.log`。
/// 每条记录是一个事件名加若干字段，值为 nil 的字段省略。
enum Diagnostics {
    typealias Level = DiagnosticLine.Level

    private static let logger = Logger(subsystem: "io.github.yinanzhaoxometry.splitted", category: "diagnostics")

    static let logFileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Splitted/splitted.log")

    private static let file = RotatingLogFile(url: logFileURL)

    /// debug 级别的记录（窗口移动、改大小这类高频事件）只进系统日志。M6 改为跟随设置里的“详细日志”。
    private static let writesDebugToFile = false

    static func record(_ event: String, level: Level = .info, _ fields: KeyValuePairs<String, Any?> = [:]) {
        let pairs = fields.compactMap { key, value in
            value.map { (key: key, value: describe($0)) }
        }
        let line = DiagnosticLine.format(date: .now, level: level, event: event, fields: pairs)
        logger.log(level: level.osLogType, "\(line, privacy: .public)")
        if level != .debug || writesDebugToFile {
            file.append(line)
        }
    }

    private static func describe(_ value: Any) -> String {
        switch value {
        case let rect as CGRect: DiagnosticLine.describe(rect)
        case let duration as Duration: String(duration.milliseconds)
        default: String(describing: value)
        }
    }
}

extension Duration {
    /// 取整到毫秒，用于日志字段。
    var milliseconds: Int64 {
        let (seconds, attoseconds) = components
        return seconds * 1000 + attoseconds / 1_000_000_000_000_000
    }
}

private extension DiagnosticLine.Level {
    var osLogType: OSLogType {
        switch self {
        case .debug: .debug
        case .info: .info
        case .notice: .default
        case .warning: .error
        case .error: .fault
        }
    }
}
