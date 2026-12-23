import AppKit
import AVFoundation
import ApplicationServices
import CoreGraphics

/// File IO and snapshot loading for the settings window.
@MainActor
enum SettingsIO {
    static func url(_ file: ConfigFile) -> URL {
        AppPaths.configDir().appendingPathComponent(file.rawValue)
    }

    static func readText(_ file: ConfigFile) -> String? {
        ConfigStore.readText(url(file))
    }

    static func writeText(_ file: ConfigFile, _ text: String) throws {
        let target = url(file)
        let dir = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try Data(text.utf8).write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    static func loadSnapshot() -> ConfigSnapshot {
        var snapshot = ConfigSnapshot()
        if let text = readText(.general), let value = ConfigCodec.parseGeneral(text).value { snapshot.general = value }
        if let text = readText(.asr), let value = ConfigCodec.parseAsr(text).value { snapshot.asr = value }
        if let text = readText(.llm), let value = ConfigCodec.parseLlm(text).value { snapshot.llm = value }
        if let text = readText(.replacements), let value = ConfigCodec.parseReplacements(text).value { snapshot.replacements = value }
        if let text = readText(.debug), let value = ConfigCodec.parseDebug(text).value { snapshot.debug = value }
        return snapshot
    }

    /// Updates only `input_device` in general.toml (used by the compact panel's mic menu).
    @discardableResult
    static func updateInputDevice(uid: String) -> Bool {
        guard let original = readText(.general),
              let old = ConfigCodec.parseGeneral(original).value else { return false }
        var updated = old
        updated.inputDevice = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = SettingsWriteback.updateGeneral(original: original, old: old, new: updated)
        do {
            try writeText(.general, text)
            return true
        } catch {
            return false
        }
    }
}

@MainActor
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

struct SettingsValidationError: Error {
    let message: String
}

/// Deep links to the exact Privacy & Security panes used by the debug page.
enum SystemSettingsLinks {
    static let microphone = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    static let inputMonitoring = "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
}

@MainActor
func requireInt(_ field: NSTextField, _ name: String, min: Int? = nil, max: Int? = nil) throws -> Int {
    let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let value = Int(raw) else { throw SettingsValidationError(message: "\(name) 必须是整数") }
    if let min, value < min { throw SettingsValidationError(message: "\(name) 不能小于 \(min)") }
    if let max, value > max { throw SettingsValidationError(message: "\(name) 不能大于 \(max)") }
    return value
}

@MainActor
func requireDouble(_ field: NSTextField, _ name: String, min: Double? = nil, max: Double? = nil) throws -> Double {
    let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let value = Double(raw), value.isFinite else {
        throw SettingsValidationError(message: "\(name) 必须是数字")
    }
    if let min, value < min { throw SettingsValidationError(message: "\(name) 不能小于 \(min)") }
    if let max, value > max { throw SettingsValidationError(message: "\(name) 不能大于 \(max)") }
    return value
}

@MainActor
func requireOptionalDouble(_ field: NSTextField, _ name: String) throws -> Double? {
    let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    if raw.isEmpty { return nil }
    return try requireDouble(field, name)
}

@MainActor
final class ActionButton: NSButton {
    private var handler: (() -> Void)?

    init(title: String, frame: NSRect, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: frame)
        self.title = title
        bezelStyle = .rounded
        font = .systemFont(ofSize: 12)
        target = self
        action = #selector(fire)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) unsupported")
    }

    @objc private func fire() {
        handler?()
    }
}

/// Manual-frame form helper for the fixed-size settings pages (flipped coordinates).
@MainActor
final class SettingsForm {
    let view: FlippedView

    init(size: NSSize = NSSize(width: 536, height: 344)) {
        view = FlippedView(frame: NSRect(origin: .zero, size: size))
    }

    @discardableResult
    func label(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat = 110, align: NSTextAlignment = .right, small: Bool = true) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.frame = NSRect(x: x, y: y, width: width, height: 18)
        field.alignment = align
        field.font = .systemFont(ofSize: small ? 12 : 13)
        field.lineBreakMode = .byTruncatingTail
        view.addSubview(field)
        return field
    }

    @discardableResult
    func field(_ value: String, x: CGFloat, y: CGFloat, width: CGFloat = 140, secure: Bool = false, placeholder: String = "") -> NSTextField {
        let field: NSTextField = secure ? NSSecureTextField() : NSTextField()
        field.frame = NSRect(x: x, y: y, width: width, height: 22)
        field.font = .systemFont(ofSize: 12)
        field.stringValue = value
        field.placeholderString = placeholder
        field.isEditable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        view.addSubview(field)
        return field
    }

    @discardableResult
    func checkbox(_ title: String, on: Bool, x: CGFloat, y: CGFloat, width: CGFloat = 240) -> NSButton {
        let button = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        button.frame = NSRect(x: x, y: y, width: width, height: 20)
        button.state = on ? .on : .off
        button.font = .systemFont(ofSize: 12)
        view.addSubview(button)
        return button
    }

    @discardableResult
    func popup(_ items: [String], selected: String, x: CGFloat, y: CGFloat, width: CGFloat = 140) -> NSPopUpButton {
        var titles = items
        if !selected.isEmpty, !titles.contains(selected) {
            titles.append(selected)
        }
        let popup = NSPopUpButton(frame: NSRect(x: x, y: y, width: width, height: 24), pullsDown: false)
        popup.font = .systemFont(ofSize: 12)
        popup.addItems(withTitles: titles)
        if titles.contains(selected) {
            popup.selectItem(withTitle: selected)
        }
        view.addSubview(popup)
        return popup
    }

    @discardableResult
    func button(_ title: String, x: CGFloat, y: CGFloat, width: CGFloat = 80, height: CGFloat = 24, action: @escaping () -> Void) -> NSButton {
        let button = ActionButton(title: title, frame: NSRect(x: x, y: y, width: width, height: height), handler: action)
        view.addSubview(button)
        return button
    }

    @discardableResult
    func wrappingLabel(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat = 30) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "")
        label.frame = NSRect(x: x, y: y, width: width, height: height)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 2
        view.addSubview(label)
        return label
    }
}

@MainActor
func showSettingsStatus(_ label: NSTextField, message: String, isError: Bool) {
    label.stringValue = message
    label.textColor = isError ? .systemRed : .secondaryLabelColor
}
