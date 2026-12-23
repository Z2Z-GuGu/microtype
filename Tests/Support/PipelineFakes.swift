import AppKit
import Foundation

@MainActor
final class FakeClock {
    var now: Double = 1_000
    func advance(_ seconds: Double) { now += seconds }
}

@MainActor
final class ConfigBox {
    var snapshot: ConfigSnapshot
    init(_ snapshot: ConfigSnapshot) { self.snapshot = snapshot }
}

@MainActor
final class FakePanel: PanelPresenting {
    enum Event: Equatable {
        case recording
        case updateRecording(level: Float, duration: Double, prefix: String, optimized: String, pending: String)
        case transcribing(asr: String)
        case ready(asr: String, polished: String?, polishFailed: Bool)
        case error(message: String, canRetry: Bool)
        case hide
    }

    private(set) var events: [Event] = []
    private(set) var visible = false
    private(set) var lastPartial: String = ""
    private(set) var lastPrefix: String = ""
    private(set) var lastOptimized: String = ""
    private(set) var lastPending: String = ""

    var last: Event? { events.last }

    var lastError: (message: String, canRetry: Bool)? {
        if case .error(let message, let canRetry) = events.last { return (message, canRetry) }
        return nil
    }

    var lastReady: (asr: String, polished: String?, polishFailed: Bool)? {
        if case .ready(let asr, let polished, let failed) = events.last { return (asr, polished, failed) }
        return nil
    }

    var readyEvents: [(asr: String, polished: String?, polishFailed: Bool)] {
        events.compactMap {
            if case .ready(let asr, let polished, let failed) = $0 { return (asr, polished, failed) }
            return nil
        }
    }

    var errorEvents: [(message: String, canRetry: Bool)] {
        events.compactMap {
            if case .error(let message, let canRetry) = $0 { return (message, canRetry) }
            return nil
        }
    }

    func showRecording(level: Float, duration: Double, prefix: String, at cursorRect: NSRect?) {
        visible = true
        lastPrefix = prefix
        lastPartial = prefix
        lastOptimized = ""
        lastPending = ""
        events.append(.recording)
    }

    func updateRecording(level: Float, duration: Double, prefix: String, optimized: String, pending: String) {
        lastPrefix = prefix
        lastOptimized = optimized
        lastPending = pending
        lastPartial = TextJoiner.join([prefix, optimized, pending])
        events.append(.updateRecording(level: level, duration: duration, prefix: prefix, optimized: optimized, pending: pending))
    }

    func showTranscribing(asr: String, timings: PanelTimings) {
        visible = true
        if !asr.isEmpty { lastPartial = asr }
        events.append(.transcribing(asr: asr))
    }

    func showReady(asr: String, polished: String?, polishFailed: Bool, timings: PanelTimings) {
        visible = true
        events.append(.ready(asr: asr, polished: polished, polishFailed: polishFailed))
    }

    func showError(message: String, canRetry: Bool, timings: PanelTimings) {
        visible = true
        events.append(.error(message: message, canRetry: canRetry))
    }

    func hide() {
        visible = false
        events.append(.hide)
    }
}

@MainActor
final class FakeAudio: AudioCapturing {
    var pcm: [Int16] = Array(repeating: 1_000, count: 1_600)
    var startError: AudioCaptureError?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var cancelCount = 0
    private(set) var running = false
    private(set) var lastConfig: GeneralConfig?

    private var levelHandler: (@MainActor @Sendable (Float) -> Void)?
    private var limitHandler: (@MainActor @Sendable () -> Void)?
    private var startFailedHandler: (@MainActor @Sendable (AudioCaptureError) -> Void)?

    func start(
        config: GeneralConfig,
        onLevel: @escaping @MainActor @Sendable (Float) -> Void,
        onLimitReached: @escaping @MainActor @Sendable () -> Void,
        onStartFailed: @escaping @MainActor @Sendable (AudioCaptureError) -> Void
    ) throws {
        startCount += 1
        lastConfig = config
        if let startError { throw startError }
        running = true
        levelHandler = onLevel
        limitHandler = onLimitReached
        startFailedHandler = onStartFailed
    }

    func stop() -> AudioRecordingResult {
        stopCount += 1
        running = false
        let durationMs = Double(pcm.count) / 16.0
        return AudioRecordingResult(pcm: pcm, sampleRate: 16_000, durationMs: durationMs, bytes: pcm.count * 2)
    }

    func cancel() {
        cancelCount += 1
        running = false
        levelHandler = nil
        limitHandler = nil
        startFailedHandler = nil
    }

    func snapshotPCM() -> [Int16] { pcm }

    /// Test hooks: simulate audio-thread callbacks.
    func emitLevel(db: Float) { levelHandler?(db) }
    func emitLimit() { limitHandler?() }
    /// Simulates an asynchronous engine-start failure reported after `start` returned.
    func emitStartFailed(_ error: AudioCaptureError) {
        running = false
        startFailedHandler?(error)
    }
}

@MainActor
final class FakeDucker: VolumeDucking {
    private(set) var starts: [(ratio: Float, rampMs: Double)] = []
    private(set) var stopCount = 0
    private(set) var restoreCount = 0
    private(set) var active = false

    func startDuck(ratio: Float, rampMs: Double) {
        starts.append((ratio, rampMs))
        active = true
    }

    func stopDuck() {
        stopCount += 1
        active = false
    }

    func restoreImmediately() {
        restoreCount += 1
        active = false
    }
}

@MainActor
final class FakeAsr: AsrTranscribing {
    var handler: (Data, AsrConfig, String?) async throws -> String
    private(set) var calls: [(bytes: Int, language: String?)] = []

    init(handler: @escaping (Data, AsrConfig, String?) async throws -> String) {
        self.handler = handler
    }

    static func returning(_ text: String) -> FakeAsr {
        FakeAsr { _, _, _ in text }
    }

    static func failing(_ error: Error) -> FakeAsr {
        FakeAsr { _, _, _ in throw error }
    }

    func transcribe(wav: Data, config: AsrConfig, language: String?) async throws -> String {
        calls.append((wav.count, language))
        return try await handler(wav, config, language)
    }
}

@MainActor
final class FakeLlm: LlmPolishing {
    typealias Handler = @MainActor (String, LlmConfig, [String], @MainActor (String) -> Void) async throws -> String

    var handler: Handler
    private(set) var calls: [(text: String, dictionary: [String], config: LlmConfig)] = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    /// Streams the given deltas and returns their concatenation.
    static func streaming(_ deltas: [String], delayMs: Int = 0) -> FakeLlm {
        FakeLlm { _, _, _, onDelta in
            var full = ""
            for delta in deltas {
                if delayMs > 0 {
                    try await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
                } else {
                    await Task.yield()
                }
                full += delta
                onDelta(delta)
            }
            return full
        }
    }

    static func failing(_ error: Error) -> FakeLlm {
        FakeLlm { _, _, _, _ in throw error }
    }

    func polish(
        text: String,
        config: LlmConfig,
        dictionary: [String],
        onDelta: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        calls.append((text, dictionary, config))
        return try await handler(text, config, dictionary, onDelta)
    }
}

final class ScriptedReplacer: TextReplacing {
    var asr: (String) -> String = { $0 }
    var llm: (String) -> String = { $0 }
    private(set) var stages: [ReplacementStage] = []
    private(set) var inputs: [String] = []

    func apply(_ text: String, stage: ReplacementStage) -> String {
        stages.append(stage)
        inputs.append(text)
        switch stage {
        case .asr: return asr(text)
        case .llm: return llm(text)
        }
    }
}

@MainActor
final class FakeClient: TextInserting {
    var rect: NSRect? = NSRect(x: 200, y: 300, width: 2, height: 18)
    private(set) var inserted: [String] = []
    private(set) var ranges: [NSRange] = []

    func cursorRect() -> NSRect? { rect }

    func insert(_ text: String, replacementRange: NSRange) {
        inserted.append(text)
        ranges.append(replacementRange)
    }
}

/// Polls until `condition` holds or the timeout expires (records a failure on timeout).
@MainActor
func waitUntil(
    timeoutMs: Int = 2_000,
    _ condition: () -> Bool,
    file: StaticString = #fileID,
    line: UInt = #line
) async {
    let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
    while !condition() {
        if Date() >= deadline {
            recordFailure("waitUntil timed out after \(timeoutMs)ms", file: file, line: line)
            return
        }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
}

/// Lets queued main-actor work run for a short while.
@MainActor
func drainMainActor(rounds: Int = 20) async {
    for _ in 0..<rounds {
        await Task.yield()
    }
}

/// Builds a pipeline fully wired to fakes. `transport` drives the real OpenAiCompatAsr client.
@MainActor
struct PipelineHarness {
    let clock: FakeClock
    let panel: FakePanel
    let audio: FakeAudio
    let ducker: FakeDucker
    let client: FakeClient
    let replacer: TextReplacing
    let config: ConfigBox
    let llm: FakeLlm?
    let pipeline: VoicePipeline

    init(
        transport: FakeHttpTransport? = nil,
        asr: AsrTranscribing? = nil,
        llm: FakeLlm? = nil,
        replacer: TextReplacing = ScriptedReplacer(),
        secureInput: Bool = false,
        config customize: (inout ConfigSnapshot) -> Void = { _ in }
    ) {
        let clock = FakeClock()
        let panel = FakePanel()
        let audio = FakeAudio()
        let ducker = FakeDucker()
        let client = FakeClient()
        let box = ConfigBox(ConfigSnapshot())
        box.snapshot.asr.baseUrl = "https://api.example.test/v1"
        box.snapshot.asr.model = "whisper-test"
        box.snapshot.asr.apiKey = "sk-test"
        box.snapshot.llm.baseUrl = "https://llm.example.test/v1"
        box.snapshot.llm.model = "llm-test"
        box.snapshot.llm.apiKey = "sk-test"
        // Partial pseudo-streaming is opt-in for flow tests (the default 900ms ticker would
        // race with short deterministic assertions); partial tests enable it explicitly.
        box.snapshot.general.partialIntervalMs = 0
        customize(&box.snapshot)
        let secure = secureInput
        let resolver: AsrTranscribing
        if let asr {
            resolver = asr
        } else {
            resolver = OpenAiCompatAsr(transport: transport ?? FakeHttpTransport.ok("{\"text\":\"\"}"))
        }
        let pipeline = VoicePipeline(dependencies: .init(
            panel: panel,
            audio: audio,
            ducker: ducker,
            asr: resolver,
            llm: llm,
            replacer: replacer,
            configProvider: { box.snapshot },
            clientProvider: { client },
            secureInputProvider: { secure },
            now: { clock.now }
        ))
        self.clock = clock
        self.panel = panel
        self.audio = audio
        self.ducker = ducker
        self.client = client
        self.replacer = replacer
        self.config = box
        self.llm = llm
        self.pipeline = pipeline
    }

    /// trigger → record → release, ending right after the audio was handed to ASR.
    func recordAndRelease() {
        pipeline.triggerPressed()
        pipeline.triggerReleased()
    }
}

extension FakeHttpTransport {
    static func json(_ text: String, status: Int = 200) -> FakeHttpTransport {
        let data = try! JSONSerialization.data(withJSONObject: ["text": text])
        return .ok(String(decoding: data, as: UTF8.self), status: status)
    }
}

/// Thread-safe counter for scripted transports.
final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let current = value
        value += 1
        return current
    }
}
