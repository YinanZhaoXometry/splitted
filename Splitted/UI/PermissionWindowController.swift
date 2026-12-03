import AppKit
import SwiftUI

@MainActor
final class PermissionWindowController {
    private let bundleID: String
    private let openSystemSettings: () -> Void
    private var window: NSWindow?

    init(bundleID: String, openSystemSettings: @escaping () -> Void) {
        self.bundleID = bundleID
        self.openSystemSettings = openSystemSettings
    }

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    private func makeWindow() -> NSWindow {
        let view = PermissionGuideView(bundleID: bundleID, openSystemSettings: openSystemSettings)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = String(localized: "Splitted Setup")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}

struct PermissionGuideView: View {
    let bundleID: String
    let openSystemSettings: () -> Void

    private var resetCommand: String {
        "tccutil reset Accessibility \(bundleID)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.split.2x2")
                    .font(.system(size: 32))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("Splitted needs Accessibility access")
                    .font(.title2.bold())
            }

            Text("Splitted moves and resizes the windows of other apps. macOS only allows this for apps you turn on under Privacy & Security → Accessibility.")

            Text("Splitted only reads the position, size, title, and owning app of each window. It never reads window contents and never connects to the internet.")
                .foregroundStyle(.secondary)

            Text("Once you turn on Splitted in that list, it starts working right away. No restart needed.")

            DisclosureGroup("Already turned on, but still not working?") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("The permission record may be out of date, for example after Splitted was rebuilt with a different signing certificate. Run this command in Terminal, then turn Splitted on again:")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text(verbatim: resetCommand)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(resetCommand, forType: .string)
                        }
                    }
                    .padding(8)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
                .padding(.top, 8)
            }

            HStack {
                Spacer()
                Button("Open System Settings", action: openSystemSettings)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 480)
    }
}
