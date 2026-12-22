import AppKit

/// Settings window hosted inside the IME process (opened by the `settings_key`, default `v`).
/// Five pages read the TOML files directly and write back minimal edits (order/comments kept).
@MainActor
final class SettingsWindowController: NSObject, SettingsPresenting, NSWindowDelegate {
    static let shared = SettingsWindowController()

    static let windowSize = NSSize(width: 560, height: 420)
    static let tabTitles = ["通用", "ASR", "LLM", "替换", "调试"]

    private var window: NSWindow?
    private var tabView: NSTabView?
    private let pages: [SettingsPageController]

    private override init() {
        pages = [
            GeneralPageController(),
            AsrPageController(),
            LlmPageController(),
            ReplacementsPageController(),
            DebugPageController(),
        ]
        super.init()
    }

    var isVisible: Bool {
        window?.isVisible ?? false
    }

    func showSettings() {
        if window == nil {
            buildWindow()
        }
        reloadAll()
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    func hideSettings() {
        window?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        (pages.last as? DebugPageController)?.stopTimer()
    }

    /// Reloads every page from the current TOML files on disk.
    func reloadAll() {
        let snapshot = SettingsIO.loadSnapshot()
        for page in pages {
            page.reload(from: snapshot)
        }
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

        for (index, title) in SettingsWindowController.tabTitles.enumerated() {
            let item = NSTabViewItem(identifier: title)
            item.label = title
            item.view = pages[index].view
            tabs.addTabViewItem(item)
        }

        let content = NSView(frame: NSRect(origin: .zero, size: SettingsWindowController.windowSize))
        content.addSubview(tabs)
        win.contentView = content
        self.tabView = tabs
        self.window = win
    }
}
