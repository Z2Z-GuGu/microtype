import AppKit

/// Optional settings window hosted inside the IME process (opened by the `settings_key`, default `v`).
/// T1.4 provides the shell with five tabs; form controls are filled in T6.1.
@MainActor
final class SettingsWindowController: NSObject, SettingsPresenting, NSWindowDelegate {
    static let shared = SettingsWindowController()

    static let windowSize = NSSize(width: 560, height: 420)
    static let tabTitles = ["通用", "ASR", "LLM", "替换", "调试"]

    private var window: NSWindow?
    private var tabView: NSTabView?

    private override init() {
        super.init()
    }

    var isVisible: Bool {
        window?.isVisible ?? false
    }

    func showSettings() {
        if window == nil {
            buildWindow()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    func hideSettings() {
        window?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Window is retained for reuse; nothing else to clean up in the shell.
    }

    private func buildWindow() {
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: SettingsWindowController.windowSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Microtype 设置"
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.setFrameAutosaveName("MicrotypeSettingsWindow")

        let tabs = NSTabView(frame: NSRect(origin: .zero, size: SettingsWindowController.windowSize))
        tabs.autoresizingMask = [.width, .height]
        tabs.tabViewType = .topTabsBezelBorder

        for title in SettingsWindowController.tabTitles {
            let item = NSTabViewItem(identifier: title)
            item.label = title
            let view = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 360))
            let placeholder = NSTextField(labelWithString: "\(title)设置")
            placeholder.frame = NSRect(x: 20, y: 320, width: 300, height: 20)
            placeholder.textColor = .secondaryLabelColor
            view.addSubview(placeholder)
            item.view = view
            tabs.addTabViewItem(item)
        }

        let content = NSView(frame: NSRect(origin: .zero, size: SettingsWindowController.windowSize))
        content.addSubview(tabs)
        win.contentView = content
        self.tabView = tabs
        self.window = win
    }
}
