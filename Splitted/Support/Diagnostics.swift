import os

/// 日志入口。M2 会在这里加上本地日志文件。
enum Diagnostics {
    private static let subsystem = "io.github.yinanzhaoxometry.splitted"

    static let app = Logger(subsystem: subsystem, category: "app")
    static let permissions = Logger(subsystem: subsystem, category: "permissions")
}
