import AppKit
import Darwin

// The control client can run from a headless shell without opening another window.
let arguments = CommandLine.arguments.dropFirst()
if arguments.first == "--ctl" {
    exit(PaneControlCLI.run(Array(arguments.dropFirst())))
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let workspace = WorkspaceController()
    private let controls = PaneControlServer()

    func applicationDidFinishLaunching(_ notification: Notification) {
        workspace.installMenus()
        workspace.openWindow()
        do {
            try controls.start { [weak self] command in
                guard let self else {
                    throw NSError(domain: "PaneTerm", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "栖窗正在退出。"
                    ])
                }
                return try self.workspace.execute(command)
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "外部指令暂时不可用"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            if let window = NSApp.windows.first {
                alert.beginSheetModal(for: window)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { workspace.openWindow() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        workspace.confirmQuit() ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        controls.stop()
        workspace.shutdown()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
