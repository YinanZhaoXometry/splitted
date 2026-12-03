import AppKit
import ApplicationServices

/// 给每个被跟踪的应用建一个 `AXObserver` 和一个 `AppConnection`。
///
/// 监听的回调在主线程的运行循环上触发，这里只把通知原样转给对应应用的连接，不做任何辅助功能调用。
@MainActor
final class AXObserverHub {
    private struct Entry {
        let connection: AppConnection
        let observer: AXObserver
        let source: CFRunLoopSource
    }

    /// 回调只拿到 `AXObserver`，靠它找到连接。
    private static var connectionsByObserver: [ObjectIdentifier: AppConnection] = [:]

    let updates: AsyncStream<ConnectionUpdate>
    private let continuation: AsyncStream<ConnectionUpdate>.Continuation
    private var entries: [pid_t: Entry] = [:]

    init() {
        (updates, continuation) = AsyncStream.makeStream(of: ConnectionUpdate.self)
    }

    var trackedPIDs: Set<pid_t> { Set(entries.keys) }

    func connection(for pid: pid_t) -> AppConnection? {
        entries[pid]?.connection
    }

    func isCurrent(_ connection: AppConnection) -> Bool {
        entries[connection.pid]?.connection === connection
    }

    /// 开始跟踪一个应用；已经在跟踪就什么也不做。
    func track(_ app: NSRunningApplication, reason: String) {
        let pid = app.processIdentifier
        guard entries[pid] == nil else { return }

        var created: AXObserver?
        let error = AXObserverCreate(pid, observerCallback, &created)
        guard error == .success, let observer = created else {
            Diagnostics.record("observer.createFailed", level: .error, [
                "bundle": app.bundleIdentifier, "pid": pid, "axError": error.rawValue,
            ])
            return
        }
        let source = AXObserverGetRunLoopSource(observer)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)

        let connection = AppConnection(
            pid: pid,
            bundleID: app.bundleIdentifier,
            observer: AXObserverBox(raw: observer),
            updates: continuation
        )
        entries[pid] = Entry(connection: connection, observer: observer, source: source)
        Self.connectionsByObserver[ObjectIdentifier(observer)] = connection
        Diagnostics.record("app.tracked", ["bundle": app.bundleIdentifier, "pid": pid, "reason": reason])
        connection.start()
    }

    func untrack(pid: pid_t) {
        guard let entry = entries.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), entry.source, .commonModes)
        Self.connectionsByObserver.removeValue(forKey: ObjectIdentifier(entry.observer))
        entry.connection.invalidate()
    }

    func untrackAll() {
        for pid in entries.keys {
            untrack(pid: pid)
        }
    }

    fileprivate static func deliver(observer: AXObserverBox, element: AXElement, notification: String, windowID: CGWindowID?) {
        connectionsByObserver[ObjectIdentifier(observer.raw)]?.send(
            .notification(notification, element, windowID: windowID)
        )
    }
}

/// 注册窗口级通知时，refcon 里存的是窗口编号；应用级通知为 nil。
private func observerCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    let windowID = refcon.map { CGWindowID(truncatingIfNeeded: UInt(bitPattern: $0)) }
    let observer = AXObserverBox(raw: observer)
    let element = AXElement(raw: element)
    let name = notification as String
    MainActor.assumeIsolated {
        AXObserverHub.deliver(observer: observer, element: element, notification: name, windowID: windowID)
    }
}
