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
    let ducker: DuckerSession
    let asr: OpenAiCompatAsr
    let llm: OpenAiCompatLlm
    let replacer: Replacer
    private let bridge = ClientBridge()
    private(set) var pipeline: VoicePipeline!
    private let holdMonitor = HoldKeyMonitor()
    private var appliedTrigger: TriggerSpec
    private var appliedHoldMs: Double
    private var signalSources: [DispatchSourceSignal] = []
    private var started = false
    /// True when a modifier trigger has no event tap (missing Input Monitoring) and we fall
    /// back to a regular-key two-stage toggle (F5) handled through the IME event stream.
    private(set) var usingDegradedToggle = false

    private init() {
        let configManager = ConfigManager(watch: false)
        self.configManager = configManager
        self.panel = PreviewPanel()
        self.audio = AudioCaptureEngine()
        self.ducker = DuckerSession()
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
        holdMonitor.reconfigure(trigger: appliedTrigger, holdMs: appliedHoldMs)
        configManager.onChange = { [weak self] snapshot in
            self?.configurationChanged(snapshot)
        }
    }

    func start() {
        guard !started else { return }
        started = true
        startHoldMonitor()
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
        _ = holdMonitor.start { [weak self] event in
            guard let self else { return }
            switch event {
            case .holdBegan:
                self.pipeline.triggerPressed()
            case .holdEnded:
                self.pipeline.triggerReleased()
            case .togglePressed:
                self.pipeline.triggerPressed()
            }
        }
        usingDegradedToggle = appliedTrigger.isModifier && holdMonitor.isDegraded && !holdMonitor.isRunning
        if usingDegradedToggle {
            Log.shared.event(.warn, .ime, "holdkey_degraded_toggle", fields: [("key", "f5")])
        }
    }

    private func configurationChanged(_ snapshot: ConfigSnapshot) {
        replacer.update(rules: snapshot.replacements.rules)
        let trigger = snapshot.general.triggerSpec
        let holdMs = Double(snapshot.general.holdMs)
        guard trigger != appliedTrigger || holdMs != appliedHoldMs else { return }
        appliedTrigger = trigger
        appliedHoldMs = holdMs
        // Do not drop the release event of an in-flight recording; apply on the next start.
        guard pipeline.state != .recording else { return }
        startHoldMonitor()
    }

    func attachClient(_ client: Any?) {
        bridge.client = client as AnyObject?
    }

    func activate(client: Any?) {
        bridge.client = client as AnyObject?
        let stateBefore = pipeline.state
        if stateBefore != .idle {
            pipeline.deactivate()
        }
        panel.hidePanel()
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

    func deactivate(client: Any?) {
        pipeline.deactivate()
        bridge.client = nil
        Log.shared.event(.info, .ime, "server_deactivated")
    }

    func processWillExit() {
        pipeline.processWillExit()
        holdMonitor.stop()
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

func permissionStateLabel(_ status: AVAuthorizationStatus) -> String {
    switch status {
    case .authorized: return "authorized"
    case .denied: return "denied"
    case .restricted: return "restricted"
    case .notDetermined: return "not_determined"
    @unknown default: return "unknown"
    }
}
