import AVFoundation
import AppKit
import Carbon
import Foundation

@MainActor
final class AppRuntime {
    static let shared = AppRuntime()

    let configManager: ConfigManager
    let panel: PreviewPanel
    let audio: AudioCaptureEngine
    let ducker: BackgroundDuckerSession
    let asr: OpenAiCompatAsr
    let llm: OpenAiCompatLlm
    let replacer: Replacer
    private let bridge = ClientBridge()
    private(set) var pipeline: VoicePipeline!
    private let holdMonitor = HoldKeyMonitor()
    /// The input controller whose client currently has focus. Used to refresh the caret client
    /// right before a hold-key recording starts (focus can change without any key event going
    /// through `handle`, e.g. clicking into another window and holding Shift directly).
    private weak var activeController: MicrotypeInputController?
    private var appliedTrigger: TriggerSpec
    private var appliedHoldMs: Double
    private var signalSources: [DispatchSourceSignal] = []
    private var started = false
    /// True between IMK `activateServer` and `deactivateServer`. The global hold-key monitor
    /// only runs while Microtype is the active input source (or launched as an IME), so a
    /// standalone launch or another input source never triggers recording/panels.
    private(set) var isActive = false
    /// True when a modifier trigger has no event tap (missing Input Monitoring) and we fall
    /// back to a regular-key two-stage toggle (F5) handled through the IME event stream.
    private(set) var usingDegradedToggle = false

    private init() {
        let configManager = ConfigManager(watch: false)
        self.configManager = configManager
        self.panel = PreviewPanel()
        self.audio = AudioCaptureEngine()
        self.ducker = BackgroundDuckerSession()
        self.asr = OpenAiCompatAsr()
        self.llm = OpenAiCompatLlm()
        let snapshot = configManager.snapshot
        self.replacer = Replacer(rules: snapshot.replacements.rules)
        self.appliedTrigger = snapshot.general.triggerSpec
        self.appliedHoldMs = Double(snapshot.general.holdMs)
        let bridge = self.bridge
        let pipeline = VoicePipeline(dependencies: .init(
            panel: panel,
            audio: audio,
            ducker: ducker,
            asr: asr,
            llm: llm,
            replacer: replacer,
            configProvider: { [weak configManager] in configManager?.snapshot ?? ConfigSnapshot() },
            clientProvider: { [weak bridge] in bridge },
            secureInputProvider: { IsSecureEventInputEnabled() }
        ))
        self.pipeline = pipeline
        panel.inputDeviceMenuProvider = { [weak configManager] in
            let selected = configManager?.snapshot.general.inputDevice ?? ""
            let choices = InputDeviceMenu.choices(devices: AudioDevices.listInputDevices(), selectedUID: selected)
            return (choices, selected)
        }
        panel.onInputDeviceSelected = { uid in
            let written = SettingsIO.updateInputDevice(uid: uid)
            Log.shared.event(written ? .info : .error, .config, "panel_input_device_selected", fields: [
                ("uid", uid),
                ("ok", written ? "1" : "0"),
            ])
        }
        panel.onOpenSettings = {
            SettingsWindowController.shared.showSettings()
        }
        panel.onVisibilityChange = { [weak self] visible in
            self?.holdMonitor.setInterceptEscape(visible)
        }
        holdMonitor.reconfigure(trigger: appliedTrigger, holdMs: appliedHoldMs)
        configManager.onChange = { [weak self] snapshot in
            self?.configurationChanged(snapshot)
        }
    }

    func start() {
        guard !started else { return }
        started = true
        configManager.startWatching()
        installSignalHandlers()
        Log.shared.event(.info, .ime, "runtime_started", fields: [
            ("trigger", appliedTrigger.displayName),
            ("hold_ms", String(format: "%.0f", appliedHoldMs)),
            ("input_monitoring", HoldKeyMonitor.hasListenPermission() ? "1" : "0"),
        ])
    }

    /// Key bindings for `HandlePolicy`: the configured bindings, with the trigger replaced by
    /// the F5 toggle fallback when the modifier hold tap is unavailable.
    var bindings: KeyBindings {
        var result = configManager.snapshot.general.bindings
        if usingDegradedToggle {
            result.trigger = .regular(keyCode: KeyCode.f5, name: "f5")
        }
        return result
    }

    private func startHoldMonitor() {
        holdMonitor.reconfigure(trigger: appliedTrigger, holdMs: appliedHoldMs)
        _ = holdMonitor.start(onEvent: { [weak self] event in
            guard let self, self.isActive else { return }
            switch event {
            case .holdBegan:
                self.refreshClientFromActiveController()
                self.pipeline.triggerPressed()
            case .holdEnded:
                self.pipeline.triggerReleased()
            case .holdCancelled:
                self.pipeline.cancelForScroll()
            case .togglePressed:
                self.refreshClientFromActiveController()
                self.pipeline.triggerPressed()
            }
        }, onEscape: { [weak self] in
            // Global fallback: some apps consume Escape (menu key equivalents / cancel
            // buttons) before IMK's `handle` sees it. The panel visibility flag arms this.
            guard let self, self.isActive else { return }
            guard self.pipeline.state != .idle || self.panel.mode != .hidden else { return }
            self.pipeline.cancel()
        })
        usingDegradedToggle = appliedTrigger.isModifier && holdMonitor.isDegraded && !holdMonitor.isRunning
        if usingDegradedToggle {
            Log.shared.event(.warn, .ime, "holdkey_degraded_toggle", fields: [("key", "f5")])
        }
    }

    /// Re-evaluates the hold-key monitor after the user grants Input Monitoring from the
    /// debug page, so hold-to-talk starts working without switching input sources.
    func refreshHoldMonitorIfActive() {
        guard isActive, pipeline.state != .recording else { return }
        startHoldMonitor()
    }

    private func configurationChanged(_ snapshot: ConfigSnapshot) {
        replacer.update(rules: snapshot.replacements.rules)
        let trigger = snapshot.general.triggerSpec
        let holdMs = Double(snapshot.general.holdMs)
        guard trigger != appliedTrigger || holdMs != appliedHoldMs else { return }
        appliedTrigger = trigger
        appliedHoldMs = holdMs
        // Do not drop the release event of an in-flight recording; apply on the next start.
        guard isActive, pipeline.state != .recording else { return }
        startHoldMonitor()
    }

    func attachClient(_ client: Any?, controller: MicrotypeInputController? = nil) {
        if let controller { activeController = controller }
        bridge.client = client as AnyObject?
    }

    /// Refreshes the caret client from the currently active input controller. Called from the
    /// hold-event callback before recording starts so a stale client from the previously
    /// focused window cannot drag the preview panel to an old caret position.
    func refreshClientFromActiveController() {
        if let controller = activeController, let client = controller.currentClientObject() {
            bridge.client = client
        }
    }

    func activate(controller: MicrotypeInputController? = nil, client: Any?) {
        if let controller { activeController = controller }
        bridge.client = client as AnyObject?
        isActive = true
        let stateBefore = pipeline.state
        if stateBefore != .idle {
            pipeline.deactivate()
        }
        panel.hidePanel()
        startHoldMonitor()
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let monitor = HoldKeyMonitor.hasListenPermission()
        Log.shared.event(.info, .ime, "server_activated", fields: [
            ("microphone", permissionStateLabel(mic)),
            ("input_monitoring", monitor ? "granted" : "missing"),
        ])
        if mic != .authorized {
            Log.shared.event(.info, .ime, "permission_missing", fields: [("which", "microphone")])
        }
        if !monitor {
            Log.shared.event(.info, .ime, "permission_missing", fields: [("which", "input_monitoring")])
        }
    }

    func deactivate(controller: MicrotypeInputController? = nil, client: Any?) {
        if let controller, let active = activeController, active !== controller {
            // A late deactivateServer from an older controller must not tear down the newly
            // focused controller's client/recording.
            Log.shared.event(.debug, .ime, "stale_deactivate_ignored")
            return
        }
        activeController = nil
        isActive = false
        pipeline.deactivate()
        holdMonitor.stop()
        usingDegradedToggle = false
        panel.hidePanel()
        bridge.client = nil
        Log.shared.event(.info, .ime, "server_deactivated")
    }

    func processWillExit() {
        isActive = false
        activeController = nil
        pipeline.processWillExit()
        holdMonitor.stop()
        usingDegradedToggle = false
        panel.hidePanel()
        configManager.stopWatching()
        Log.shared.event(.info, .ime, "runtime_stopped")
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    AppRuntime.shared.processWillExit()
                    exit(0)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }
}

/// Runs the whole volume ducking state machine (CoreAudio HAL queries and volume writes) on a
/// private serial queue so a slow Bluetooth/aggregate output device can never block the main
/// thread or the input method's key event stream.
@MainActor
final class BackgroundDuckerSession: VolumeDucking {
    private let queue: DispatchQueue
    private let session: DuckerSession

    init() {
        let q = DispatchQueue(label: "com.microtype.volume.ducker", qos: .utility)
        self.queue = q
        self.session = DuckerSession(volume: CoreAudioVolume(), scheduler: DispatchDuckerScheduler(queue: q))
    }

    func startDuck(ratio: Float, rampMs: Double) {
        let session = self.session
        queue.async {
            _ = session.start(ratio: ratio, rampMs: rampMs)
        }
    }

    func stopDuck() {
        let session = self.session
        queue.async {
            session.stop()
        }
    }

    func restoreImmediately() {
        let session = self.session
        let done = DispatchSemaphore(value: 0)
        queue.async {
            session.restoreImmediately()
            done.signal()
        }
        // Process exit path only: bounded wait so a wedged HAL cannot prevent quitting.
        _ = done.wait(timeout: .now() + 0.4)
    }
}

func permissionStateLabel(_ status: AVAuthorizationStatus) -> String {
    switch status {
    case .authorized: return "authorized"
    case .denied: return "denied"
    case .restricted: return "restricted"
    case .notDetermined: return "not_determined"
    @unknown default: return "unknown"
    }
}
