import Foundation
import AVFoundation
import CoreGraphics
import ApplicationServices

/// Entry point for `--selftest <subcommand>`; never starts IMKServer.
@MainActor
func runSelfTest(subcommand: String) -> Int32 {
    switch subcommand {
    case "config":
        return runSelfTestConfig()
    case "volume":
        return runSelfTestVolume()
    case "asr":
        return runSelfTestAsr()
    case "llm":
        return runSelfTestLlm()
    case "flow":
        return runSelfTestFlow()
    default:
        print("selftest \(subcommand): not implemented yet")
        return 1
    }
}

func defaultFileText(_ file: ConfigFile) -> String? {
    guard let dir = AppPaths.defaultsDir() else { return nil }
    return ConfigStore.readText(dir.appendingPathComponent(file.rawValue))
}

@MainActor
final class SelfTestBox<T>: @unchecked Sendable {
    var value: T?
}

@MainActor
func runSelfTestAsr() -> Int32 {
    let snapshot = ConfigManager(watch: false).snapshot
    guard snapshot.asr.isConfigured() else {
        print("SKIP asr: api_key 未配置（在 asr.toml 填写 api_key 或 api_key_env）")
        return 0
    }
    let mic = AVCaptureDevice.authorizationStatus(for: .audio)
    guard mic == .authorized else {
        print("SKIP asr: 麦克风未授权（\(permissionDescription(mic))）")
        return 0
    }
    let engine = AudioCaptureEngine()
    let startFailure = SelfTestBox<AudioCaptureError>()
    do {
        try engine.start(
            config: snapshot.general,
            onLevel: { _ in },
            onLimitReached: {},
            onStartFailed: { startFailure.value = $0 }
        )
    } catch {
        let message = (error as? AudioCaptureError)?.errorDescription ?? error.localizedDescription
        print("FAIL asr: 录音启动失败: \(message)")
        return 1
    }
    pumpRunLoop(0.2)
    if let failure = startFailure.value {
        let message = failure.errorDescription ?? "\(failure)"
        print("FAIL asr: 录音启动失败: \(message)")
        return 1
    }
    print("asr: 录音 2.0s ...")
    pumpRunLoop(2.0)
    let recording = engine.stop()
    print(String(format: "asr: recorded %.2fs %d bytes", recording.durationMs / 1000.0, recording.bytes))
    guard !recording.pcm.isEmpty else {
        print("FAIL asr: 未采集到音频")
        return 1
    }
    let wav = WavBuilder.build(pcm: recording.pcm)
    let language = snapshot.asr.language.isEmpty ? snapshot.general.language : snapshot.asr.language
    let client = OpenAiCompatAsr()
    let box = SelfTestBox<Result<String, AsrError>>()
    let started = ProcessInfo.processInfo.systemUptime
    Task { @MainActor in
        do {
            let text = try await client.transcribe(wav: wav, config: snapshot.asr, language: language)
            box.value = .success(text)
        } catch let error as AsrError {
            box.value = .failure(error)
        } catch {
            box.value = .failure(.network(error.localizedDescription))
        }
    }
    while box.value == nil {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
    let ms = (ProcessInfo.processInfo.systemUptime - started) * 1000
    switch box.value! {
    case .success(let text):
        print(String(format: "asr: http_status=200 duration_ms=%.0f chars=%d", ms, text.count))
        print("asr: text=\(text)")
        print("selftest asr OK")
        return 0
    case .failure(let error):
        print(String(format: "asr: duration_ms=%.0f error=%@", ms, error.logName))
        print("FAIL asr: \(error.userMessage)")
        return 1
    }
}

// MARK: Deterministic dry-run flow (logcheck target; never records audio or sends requests)

@MainActor
private final class FlowPanel: PanelPresenting {
    func showRecording(level: Float, duration: Double, prefix: String, at cursorRect: NSRect?) {}
    func updateRecording(level: Float, duration: Double, prefix: String, optimized: String, pending: String) {}
    func showTranscribing(asr: String, timings: PanelTimings) {}
    func showReady(asr: String, polished: String?, polishFailed: Bool, timings: PanelTimings) {}
    func showError(message: String, canRetry: Bool, timings: PanelTimings) {}
    func hide() {}
}

@MainActor
private final class FlowAudio: AudioCapturing {
    private let pcm = Array(repeating: Int16(1_200), count: 1_600)
    func start(
        config: GeneralConfig,
        onLevel: @escaping @MainActor @Sendable (Float) -> Void,
        onLimitReached: @escaping @MainActor @Sendable () -> Void,
        onStartFailed: @escaping @MainActor @Sendable (AudioCaptureError) -> Void
    ) throws {}
    func stop() -> AudioRecordingResult {
        AudioRecordingResult(pcm: pcm, sampleRate: 16_000, durationMs: 100, bytes: pcm.count * 2)
    }
    func cancel() {}
    func snapshotPCM() -> [Int16] { pcm }
}

@MainActor
private final class FlowDucker: VolumeDucking {
    func startDuck(ratio: Float, rampMs: Double) {
        Log.shared.event(.info, .volume, "volume_duck_started", fields: [("ratio", String(format: "%.2f", ratio))])
    }
    func stopDuck() {}
    func restoreImmediately() {}
    func finishRestore() {
        Log.shared.event(.info, .volume, "volume_restored", fields: [("source", "flow_selftest")])
    }
}

@MainActor
private final class FlowAsr: AsrTranscribing {
    func transcribe(wav: Data, config: AsrConfig, language: String?) async throws -> String {
        return "流程测试文本"
    }
}

@MainActor
private final class FlowLlm: LlmPolishing {
    func polish(
        text: String,
        config: LlmConfig,
        dictionary: [String],
        onDelta: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        onDelta("流程润色")
        onDelta("完成")
        return "流程润色完成"
    }
}

@MainActor
private final class FlowClient: TextInserting {
    private(set) var inserted: [String] = []
    func cursorRect() -> NSRect? { nil }
    func insert(_ text: String, replacementRange: NSRange) { inserted.append(text) }
}

@MainActor
func runSelfTestFlow() -> Int32 {
    let runId = "flow-" + String(UUID().uuidString.prefix(8))
    Log.shared.setRunId(runId)
    print("FLOW_RUN_ID=\(runId)")

    var config = ConfigSnapshot()
    config.asr.apiKey = "sk-flow-selftest"
    config.asr.baseUrl = "https://flow.invalid/v1"
    config.llm.apiKey = "sk-flow-selftest"
    config.llm.baseUrl = "https://flow.invalid/v1"
    config.llm.model = "flow-model"
    config.general.partialIntervalMs = 0
    config.debug.panelShowsTiming = true

    let panel = FlowPanel()
    let audio = FlowAudio()
    let ducker = FlowDucker()
    let asr = FlowAsr()
    let llm = FlowLlm()
    let client = FlowClient()
    let replacer = Replacer(rules: config.replacements.rules)
    let pipeline = VoicePipeline(dependencies: .init(
        panel: panel,
        audio: audio,
        ducker: ducker,
        asr: asr,
        llm: llm,
        replacer: replacer,
        configProvider: { config },
        clientProvider: { client },
        secureInputProvider: { false }
    ))

    pipeline.triggerPressed()
    pipeline.triggerReleased()
    let deadline = Date().addingTimeInterval(5)
    while pipeline.state != .ready && Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    guard pipeline.state == .ready else {
        print("FAIL flow: pipeline did not reach ready (state=\(pipeline.state.rawValue))")
        return 1
    }
    pipeline.commitPolished()
    ducker.finishRestore()
    let commitDeadline = Date().addingTimeInterval(5)
    while client.inserted.isEmpty && Date() < commitDeadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    guard client.inserted == ["流程润色完成"] else {
        print("FAIL flow: unexpected commit \(client.inserted)")
        return 1
    }
    print("flow: committed chars=\(client.inserted[0].count) events=hold_began..commit..volume_restored")
    print("selftest flow OK")
    return 0
}

@MainActor
func runSelfTestLlm() -> Int32 {
    let snapshot = ConfigManager(watch: false).snapshot
    guard snapshot.llm.enabled, snapshot.llm.isConfigured() else {
        print("SKIP llm: LLM 已禁用或 api_key 未配置（在 llm.toml 填写 api_key 或 api_key_env）")
        return 0
    }
    let sample = "呃那个我们明天上午十点开会吧"
    let client = OpenAiCompatLlm()
    let clock = ProcessInfo.processInfo.systemUptime
    let firstTokenMs = SelfTestBox<Double>()
    let result = SelfTestBox<Result<String, LlmError>>()
    let config = snapshot.llm
    let dictionary = snapshot.replacements.dictionaryTerms
    Task { @MainActor in
        do {
            let text = try await client.polish(
                text: sample,
                config: config,
                dictionary: dictionary,
                onDelta: { _ in
                    if firstTokenMs.value == nil {
                        firstTokenMs.value = (ProcessInfo.processInfo.systemUptime - clock) * 1000.0
                    }
                }
            )
            result.value = .success(text)
        } catch let error as LlmError {
            result.value = .failure(error)
        } catch {
            result.value = .failure(.network(error.localizedDescription))
        }
    }
    while result.value == nil {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
    let totalMs = (ProcessInfo.processInfo.systemUptime - clock) * 1000.0
    switch result.value! {
    case .success(let text):
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = firstTokenMs.value ?? totalMs
        print(String(format: "llm: first_token_ms=%.0f total_ms=%.0f", first, totalMs))
        print("llm: input=\(sample)")
        print("llm: output=\(trimmed)")
        guard !trimmed.isEmpty else {
            print("FAIL llm: empty output")
            return 1
        }
        print("selftest llm OK")
        return 0
    case .failure(let error):
        print(String(format: "llm: total_ms=%.0f error=%@", totalMs, error.logName))
        print("FAIL llm: \(error)")
        return 1
    }
}

func permissionDescription(_ status: AVAuthorizationStatus) -> String {
    switch status {
    case .authorized: return "已授权"
    case .denied: return "已拒绝"
    case .restricted: return "受限制"
    case .notDetermined: return "未决定"
    @unknown default: return "未知"
    }
}

@MainActor
func runSelfTestConfig() -> Int32 {
    var failed = false
    print("config dir: \(AppPaths.configDir().path)")
    guard let defaultsDir = AppPaths.defaultsDir() else {
        print("FAIL: defaults directory not found (set MICROTYPE_RESOURCES_DIR)")
        return 1
    }
    print("defaults dir: \(defaultsDir.path)")

    // 0. First-run generation: create missing config files (never overwrite existing ones).
    let created = ConfigStore.generateDefaultsIfNeeded(configDir: AppPaths.configDir(), defaultsDir: defaultsDir)
    if created.isEmpty {
        print("config files: all present (no file created)")
    } else {
        print("config files created: \(created.joined(separator: ", "))")
    }
    for file in ConfigFile.allCases {
        let url = AppPaths.configDir().appendingPathComponent(file.rawValue)
        if let perms = ConfigStore.filePermissions(url) {
            print(String(format: "permissions %@: %03o", file.rawValue, perms))
        }
    }

    // 1. Shipped defaults: parse cleanly and survive parse -> serialize -> parse.
    for file in ConfigFile.allCases {
        let path = defaultsDir.appendingPathComponent(file.rawValue)
        guard let text = ConfigStore.readText(path) else {
            print("FAIL: missing default file \(file.rawValue)")
            failed = true
            continue
        }
        let ok = validateRoundTrip(text: text, file: file)
        if !ok {
            print("FAIL: default \(file.rawValue) failed validation/roundtrip")
            failed = true
        } else {
            print("OK: default \(file.rawValue) parsed and roundtrip stable")
        }
    }

    // 2. Actual user config files (if present): report issues, errors fail the check.
    for file in ConfigFile.allCases {
        let url = AppPaths.configDir().appendingPathComponent(file.rawValue)
        guard let text = ConfigStore.readText(url) else {
            print("FAIL: \(file.rawValue) could not be generated")
            failed = true
            continue
        }
        let issues = parseIssues(text: text, file: file)
        for issue in issues {
            print("\(issue.severity == .error ? "FAIL" : "WARN"): \(issue)")
        }
        if issues.contains(where: { $0.severity == .error }) {
            failed = true
        } else {
            print("OK: \(file.rawValue) loaded from config dir")
        }
    }

    // 3. Permissions (read-only status).
    let mic = AVCaptureDevice.authorizationStatus(for: .audio)
    let inputMonitoring = CGPreflightListenEventAccess()
    print("permission microphone=\(permissionDescription(mic))")
    print("permission input_monitoring=\(inputMonitoring ? "已授权" : "未授权（自动降级为两段式按键）")")

    if failed {
        print("selftest config FAILED")
        return 1
    }
    print("selftest config OK")
    return 0
}

func parseIssues(text: String, file: ConfigFile) -> [ConfigIssue] {
    switch file {
    case .general: return ConfigCodec.parseGeneral(text).issues
    case .asr: return ConfigCodec.parseAsr(text).issues
    case .llm: return ConfigCodec.parseLlm(text).issues
    case .replacements: return ConfigCodec.parseReplacements(text).issues
    case .debug: return ConfigCodec.parseDebug(text).issues
    }
}

func validateRoundTrip(text: String, file: ConfigFile) -> Bool {
    guard let serialized = ConfigCodec.reserialize(text, file: file.rawValue) else { return false }
    switch file {
    case .general:
        let a = ConfigCodec.parseGeneral(text)
        let b = ConfigCodec.parseGeneral(serialized)
        return a.value != nil && b.value == a.value && hasNoErrors(a.issues)
    case .asr:
        let a = ConfigCodec.parseAsr(text)
        let b = ConfigCodec.parseAsr(serialized)
        return a.value != nil && b.value == a.value && hasNoErrors(a.issues)
    case .llm:
        let a = ConfigCodec.parseLlm(text)
        let b = ConfigCodec.parseLlm(serialized)
        return a.value != nil && b.value == a.value && hasNoErrors(a.issues)
    case .replacements:
        let a = ConfigCodec.parseReplacements(text)
        let b = ConfigCodec.parseReplacements(serialized)
        return a.value != nil && b.value == a.value && hasNoErrors(a.issues)
    case .debug:
        let a = ConfigCodec.parseDebug(text)
        let b = ConfigCodec.parseDebug(serialized)
        return a.value != nil && b.value == a.value && hasNoErrors(a.issues)
    }
}

func hasNoErrors(_ issues: [ConfigIssue]) -> Bool {
    !issues.contains(where: { $0.severity == .error })
}

@MainActor
func pumpRunLoop(_ seconds: Double) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
}

@MainActor
func runSelfTestVolume() -> Int32 {
    let volume = CoreAudioVolume()
    guard let device = volume.defaultOutputDevice() else {
        print("SKIP volume: no output device")
        return 0
    }
    guard let v0 = volume.readVolume(device), v0 > 0.001 else {
        print("SKIP volume: output volume is 0 or muted (device=\(device.name ?? device.uid))")
        return 0
    }
    let ratio: Float = 0.2
    let rampMs = 500.0
    let session = DuckerSession(volume: volume, scheduler: DispatchDuckerScheduler())
    guard session.start(ratio: ratio, rampMs: rampMs) else {
        print("FAIL volume: could not start ducking (v0=\(v0))")
        return 1
    }
    defer { session.restoreImmediately() }
    pumpRunLoop(rampMs / 1000.0 + 0.3)
    guard let ducked = volume.readVolume(device) else {
        print("FAIL volume: could not read ducked volume")
        return 1
    }
    session.stop()
    pumpRunLoop(rampMs / 1000.0 + 0.3)
    guard let restored = volume.readVolume(device) else {
        print("FAIL volume: could not read restored volume")
        return 1
    }
    let expectedDucked = v0 * ratio
    let duckError = abs(ducked - expectedDucked) / max(v0, 0.0001)
    let restoreError = abs(restored - v0) / max(v0, 0.0001)
    print(String(format: "volume device=%@", device.name ?? device.uid))
    print(String(format: "volume: v0=%.4f -> ducked=%.4f (expected %.4f, error=%.3f%%) -> restored=%.4f (error=%.3f%%)",
                 v0, ducked, expectedDucked, duckError * 100, restored, restoreError * 100))
    if duckError > 0.01 || restoreError > 0.01 {
        print("FAIL volume: error exceeds 1%")
        return 1
    }
    print("selftest volume OK")
    return 0
}
