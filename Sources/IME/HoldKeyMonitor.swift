import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Runs the CGEventTap (listen-only) for modifier hold detection and forwards `HoldEvent`s
/// to the main actor. When Input Monitoring is unavailable the monitor degrades to toggle mode.
final class HoldTapEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var detector: HoldKeyDetector
    private let holdMs: Double
    private let timerQueue = DispatchQueue(label: "com.microtype.holdkey.timer")
    private let onEvent: @MainActor @Sendable (HoldEvent) -> Void
    private let onEscape: @MainActor @Sendable () -> Void
    private var port: CFMachPort?
    private var interceptEscape = false
    private var activeTap = false

    init(
        trigger: TriggerSpec,
        holdMs: Double,
        mode: HoldKeyDetector.Mode,
        onEvent: @escaping @MainActor @Sendable (HoldEvent) -> Void,
        onEscape: @escaping @MainActor @Sendable () -> Void
    ) {
        self.detector = HoldKeyDetector(trigger: trigger, holdMs: holdMs, mode: mode)
        self.holdMs = holdMs
        self.onEvent = onEvent
        self.onEscape = onEscape
    }

    /// The panel is visible: Escape should close it even if the focused app swallows the key
    /// before it reaches the input method (native menu key equivalents / cancel buttons).
    func setInterceptEscape(_ enabled: Bool) {
        lock.lock()
        interceptEscape = enabled
        lock.unlock()
    }

    func setActiveTap(_ active: Bool) {
        lock.lock()
        activeTap = active
        lock.unlock()
    }

    private static func nowMs() -> Double {
        ProcessInfo.processInfo.systemUptime * 1000.0
    }

    func setPort(_ port: CFMachPort?) {
        lock.lock()
        self.port = port
        lock.unlock()
    }

    func setMode(_ mode: HoldKeyDetector.Mode) {
        lock.lock()
        detector.mode = mode
        detector.reset()
        lock.unlock()
    }

    func reset() {
        lock.lock()
        detector.reset()
        lock.unlock()
    }

    private func emit(_ events: [HoldEvent]) {
        guard !events.isEmpty else { return }
        let handler = onEvent
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                for event in events { handler(event) }
            }
        }
    }

    /// Returns true when the event must be swallowed (only possible with an active tap).
    @discardableResult
    func handleTapEvent(type: CGEventType, event: CGEvent) -> Bool {
        // The window server disables a tap that timed out or was disabled by the user; without
        // re-enabling it hold-to-talk silently stops until the input source is reactivated.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let port = self.port
            detector.reset()
            lock.unlock()
            if let port {
                CGEvent.tapEnable(tap: port, enable: true)
                Log.shared.event(.warn, .ime, "holdkey_tap_reenabled", fields: [("type", String(type.rawValue))])
            }
            return false
        }
        let now = Self.nowMs()
        var events: [HoldEvent] = []
        var shouldScheduleTimer = false
        var escapeConsumed = false
        lock.lock()
        switch type {
        case .flagsChanged:
            let modifiers = Self.keyModifiers(from: event.flags)
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            events = detector.handleFlagsChanged(modifiers: modifiers, keyCode: keyCode, at: now)
            shouldScheduleTimer = detector.isPending
        case .keyDown:
            let modifiers = Self.keyModifiers(from: event.flags)
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if keyCode == KeyCode.escape, !isRepeat, interceptEscape {
                escapeConsumed = activeTap
                lock.unlock()
                let handler = onEscape
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { handler() }
                }
                return escapeConsumed
            }
            events = detector.handleKeyDown(keyCode: keyCode, modifiers: modifiers, isRepeat: isRepeat, at: now)
        case .keyUp:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            events = detector.handleKeyUp(keyCode: keyCode, at: now)
        case .scrollWheel:
            events = detector.handleScroll(at: now)
        default:
            break
        }
        lock.unlock()
        emit(events)
        if shouldScheduleTimer {
            // Small grace period so the timer never fires a hair before `holdMs`.
            timerQueue.asyncAfter(deadline: .now() + .milliseconds(Int(holdMs) + 20)) { [weak self] in
                self?.timerFired()
            }
        }
        return false
    }

    private func timerFired() {
        let now = Self.nowMs()
        lock.lock()
        let events = detector.advance(to: now)
        lock.unlock()
        emit(events)
    }

    static func keyModifiers(from flags: CGEventFlags) -> KeyModifiers {
        var modifiers: KeyModifiers = []
        if flags.contains(.maskShift) { modifiers.insert(.shift) }
        if flags.contains(.maskControl) { modifiers.insert(.control) }
        if flags.contains(.maskAlternate) { modifiers.insert(.option) }
        if flags.contains(.maskCommand) { modifiers.insert(.command) }
        if flags.contains(.maskSecondaryFn) { modifiers.insert(.function) }
        if flags.contains(.maskAlphaShift) { modifiers.insert(.capsLock) }
        return modifiers
    }
}

@MainActor
final class HoldKeyMonitor {
    private var engine: HoldTapEngine?
    private var machPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var trigger: TriggerSpec
    private var holdMs: Double
    private var interceptEscape = false

    private(set) var isRunning = false
    private(set) var isDegraded = false
    private(set) var lastFailure: String?

    init(trigger: TriggerSpec = .modifier(.shift), holdMs: Double = 250) {
        self.trigger = trigger
        self.holdMs = holdMs
    }

    static func hasListenPermission() -> Bool {
        CGPreflightListenEventAccess()
    }

    @discardableResult
    static func requestListenPermission() -> Bool {
        if CGPreflightListenEventAccess() { return true }
        return CGRequestListenEventAccess()
    }

    /// Starts the listen-only tap for a modifier trigger. Regular-key triggers never need a tap.
    /// Returns true when the tap is active (not degraded).
    @discardableResult
    func start(
        onEvent: @escaping @MainActor @Sendable (HoldEvent) -> Void,
        onEscape: @escaping @MainActor @Sendable () -> Void = {}
    ) -> Bool {
        stop()
        if case .regular = trigger {
            isDegraded = false
            isRunning = false
            return false
        }
        let permission = CGPreflightListenEventAccess()
        var mode: HoldKeyDetector.Mode = .hold
        if !permission {
            isDegraded = true
        }
        let newEngine = HoldTapEngine(trigger: trigger, holdMs: holdMs, mode: mode, onEvent: onEvent, onEscape: onEscape)
        newEngine.setInterceptEscape(interceptEscape)
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.scrollWheel.rawValue)
        let userInfo = Unmanaged.passUnretained(newEngine).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            if let userInfo {
                let engine = Unmanaged<HoldTapEngine>.fromOpaque(userInfo).takeUnretainedValue()
                if engine.handleTapEvent(type: type, event: event) {
                    return nil
                }
            }
            return Unmanaged.passUnretained(event)
        }
        // An active tap can swallow Escape while the panel is visible; it needs Accessibility
        // permission. Fall back to a listen-only tap, which still cancels via the callback.
        var options: CGEventTapOptions = AXIsProcessTrusted() ? .defaultTap : .listenOnly
        var port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: options,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: userInfo
        )
        if port == nil, options == .defaultTap {
            options = .listenOnly
            port = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: options,
                eventsOfInterest: mask,
                callback: callback,
                userInfo: userInfo
            )
        }
        guard let port else {
            // No Input Monitoring permission: degrade to two-stage toggle presses.
            mode = .toggle
            isDegraded = true
            isRunning = false
            let fallback = HoldTapEngine(trigger: trigger, holdMs: holdMs, mode: .toggle, onEvent: onEvent, onEscape: onEscape)
            engine = fallback
            Log.shared.event(.warn, .ime, "holdkey_degraded", fields: [("reason", "tap_create_failed")])
            return false
        }
        newEngine.setActiveTap(options == .defaultTap)
        if mode == .toggle {
            newEngine.setMode(.toggle)
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            isDegraded = true
            isRunning = false
            Log.shared.event(.warn, .ime, "holdkey_degraded", fields: [("reason", "runloop_source_failed")])
            return false
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.machPort = port
        self.runLoopSource = source
        self.engine = newEngine
        newEngine.setPort(port)
        isRunning = true
        if isDegraded {
            Log.shared.event(.warn, .ime, "holdkey_degraded", fields: [("reason", "no_input_monitoring")])
        } else {
            Log.shared.event(.info, .ime, "holdkey_started", fields: [("trigger", trigger.displayName)])
        }
        return !isDegraded
    }

    func stop() {
        engine?.setPort(nil)
        if let port = machPort {
            CGEvent.tapEnable(tap: port, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(port)
        }
        machPort = nil
        runLoopSource = nil
        engine?.reset()
        engine = nil
        isRunning = false
    }

    func reconfigure(trigger: TriggerSpec, holdMs: Double) {
        self.trigger = trigger
        self.holdMs = holdMs
    }

    func reset() {
        engine?.reset()
    }

    func setInterceptEscape(_ enabled: Bool) {
        interceptEscape = enabled
        engine?.setInterceptEscape(enabled)
    }
}
