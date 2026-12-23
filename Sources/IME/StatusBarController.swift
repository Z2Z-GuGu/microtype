import AppKit

/// Menu bar item so the background input method can always be reopened or quit, even when
/// no text client is active (double-click launch, input source not yet added, failed panel).
@MainActor
final class StatusBarController: NSObject {
    private let item: NSStatusItem
    private let menu = NSMenu()

    override init() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        if let button = item.button {
            if let image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Microtype") {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "M"
            }
            button.toolTip = "Microtype"
        }
        let settingsItem = NSMenuItem(title: "打开设置…", action: #selector(openSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 Microtype", action: #selector(quit), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)
        item.menu = menu
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.showSettings()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
