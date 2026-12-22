import AppKit
import InputMethodKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppRuntime.shared.processWillExit()
        }
    }
}

let arguments = CommandLine.arguments
if arguments.count >= 2 && arguments[1] == "--version" {
    print("Microtype \(AppInfo.version)")
    exit(0)
}
if arguments.count >= 2 && arguments[1] == "--selftest" {
    let sub = arguments.count >= 3 ? arguments[2] : "config"
    let code = MainActor.assumeIsolated {
        runSelfTest(subcommand: sub)
    }
    exit(code)
}

Log.shared.event(.info, .ime, "app_started", fields: [
    ("version", AppInfo.version),
    ("os", ProcessInfo.processInfo.operatingSystemVersionString),
    ("pid", String(ProcessInfo.processInfo.processIdentifier)),
])

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
MainActor.assumeIsolated {
    AppRuntime.shared.start()
}

// IMKServer must stay strongly referenced for the process lifetime.
let imkServer = IMKServer(
    name: "com.microtype.ime_Connection",
    bundleIdentifier: AppInfo.bundleIdentifier
)
if imkServer == nil {
    Log.shared.event(.error, .ime, "imk_server_failed")
}

app.run()
