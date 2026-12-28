import AppKit
import Foundation
import os

@MainActor
protocol VolumeDucking: AnyObject {
    func startDuck(ratio: Float, rampMs: Double)
    func stopDuck()
    func restoreImmediately()
}

/// End-to-end voice dictation flow: trigger → record → ASR (final + optional streaming polish) →
/// preview panel → Space/Enter/Esc → insertText. Owns the state machine, timers and cancellations.
@MainActor
final class VoicePipeline {
    struct Dependencies {
        let panel: PanelPresenting
        let audio: AudioCapturing
        let ducker: VolumeDucking
        let asr: AsrTranscribing
        let llm: LlmPolishing?
        let replacer: TextReplacing
        let configProvider: () -> ConfigSnapshot
        let clientProvider: () -> TextInserting?
        let secureInputProvider: () -> Bool
        let now: () -> Double

        init(
            panel: PanelPresenting,
            audio: AudioCapturing,
            ducker: VolumeDucking,
            asr: AsrTranscribing,
            llm: LlmPolishing? = nil,
            replacer: TextReplacing = NoopReplacer(),
            configProvider: @escaping () -> ConfigSnapshot,
            clientProvider: @escaping () -> TextInserting? = { nil },
            secureInputProvider: @escaping () -> Bool = { false },
            now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }
        ) {
            self.panel = panel
            self.audio = audio
            self.ducker = ducker
            self.asr = asr
            self.llm = llm
            self.replacer = replacer
            self.configProvider = configProvider
            self.clientProvider = clientProvider
            self.secureInputProvider = secureInputProvider
            self.now = now
        }
    }

    private let deps: Dependencies
    private var machine = StateMachine()

    private var tickerTask: Task<Void, Never>?
    private var asrTask: Task<Void, Never>?
    private var polishTask: Task<Void, Never>?
    private(set) var commitTask: Task<Void, Never>?
    private var partialTickerTask: Task<Void, Never>?
    private var partialTask: Task<Void, Never>?
    private var partialScheduler: PartialScheduler?
    private var partialGeneration = 0
    private var streaming = StreamingPolishState()
    private var streamingPolishTask: Task<Void, Never>?
    private var streamingGeneration = 0

    /// Text from the previous uncommitted panel carried over into a new recording, so
    /// pressing Shift again appends new dictation after what was already shown instead of
    /// wiping it. Cleared when committed or cancelled.
    private struct RetainedText: Equatable {
        var raw: String
        var text: String
    }
    private var retained: RetainedText?

    private var retainedPrefixText: String { retained?.text ?? "" }

    private var currentLevel: Float = 0
    private var recordStartTime: Double = 0
    private var lastRecordingDuration: Double = 0
    private var silenceGate: SilenceGate?
    private var currentRecording: AudioRecordingResult?
    private(set) var partialText: String = ""

    private(set) var rawAsr: String = ""
    private(set) var polishedText: String?
    private(set) var finalText: String = ""
    private(set) var asrMs: Double?
    private(set) var llmFirstTokenMs: Double?
    private(set) var llmTotalMs: Double?
    private(set) var lastFailureMessage: String?
    private(set) var canRetryFromFailed = false
    private var manualRetryUsed = false

    init(dependencies: Dependencies) {
        self.deps = dependencies
    }

    var state: IMEState { machine.state }
    var currentConfig: ConfigSnapshot { deps.configProvider() }

    private var recordingElapsedMs: Double {
        max(0, (deps.now() - recordStartTime) * 1000.0)
    }

    private func timings() -> PanelTimings {
        PanelTimings(
            recordingDuration: lastRecordingDuration,
            asrMs: asrMs,
            llmMs: llmTotalMs ?? llmFirstTokenMs,
            showTiming: currentConfig.debug.panelShowsTiming
        )
    }

    // MARK: Trigger input

    /// Hold-began (modifier triggers), regular trigger press, or degraded toggle press.
    /// When the preview panel is still visible (transcribing / polishing / ready / failed),
    /// pressing Shift again reuses that panel and starts a fresh recording; the previous
    /// pending work is cancelled.
    func triggerPressed() {
        switch machine.state {
        case .recording:
            finishRecording(reason: "trigger")
        case .idle, .ready, .failed, .transcribing, .polishing:
            startRecording()
        }
    }

    /// Hold-ended (modifier trigger released). Only stops an active recording.
    func triggerReleased() {
        guard machine.state == .recording else { return }
        finishRecording(reason: "release")
    }

    private func startRecording() {
        let previousState = machine.state
        let snapshot = currentConfig
        Log.shared.event(.info, .ime, "hold_began", fields: [("state", previousState.rawValue)])

        guard !deps.secureInputProvider() else {
            Log.shared.event(.warn, .ime, "recording_blocked_secure_input")
            deps.panel.showError(message: "当前为安全输入，已禁用", canRetry: false, timings: timings())
            return
        }

        let carried = carryOverTextForNewRecording()
        cleanupPendingWork()
        guard case .success = machine.transition(.triggerPressed) else {
            Log.shared.event(.error, .ime, "recording_start_invalid_state", fields: [("state", previousState.rawValue)])
            return
        }

        silenceGate = SilenceGate(config: snapshot.general)
        currentLevel = 0
        streaming.reset()
        partialText = ""
        retained = carried
        rawAsr = ""
        polishedText = nil
        finalText = ""
        asrMs = nil
        llmFirstTokenMs = nil
        llmTotalMs = nil
        currentRecording = nil
        lastFailureMessage = nil
        canRetryFromFailed = false
        manualRetryUsed = false

        let cursor = deps.clientProvider()?.cursorRect()
        Log.shared.event(.debug, .ime, "caret_rect", fields: [
            ("found", cursor == nil ? "0" : "1"),
            ("x", cursor.map { String(format: "%.0f", $0.origin.x) } ?? ""),
            ("y", cursor.map { String(format: "%.0f", $0.origin.y) } ?? ""),
            ("w", cursor.map { String(format: "%.0f", $0.size.width) } ?? ""),
            ("h", cursor.map { String(format: "%.0f", $0.size.height) } ?? ""),
        ])
        deps.panel.showRecording(level: 0, duration: 0, prefix: retainedPrefixText, at: cursor)

        do {
            try deps.audio.start(
                config: snapshot.general,
                onLevel: { [weak self] level in self?.handleLevel(level) },
                onLimitReached: { [weak self] in self?.finishRecording(reason: "buffer_limit") },
                onStartFailed: { [weak self] error in self?.handleAudioStartFailed(error) }
            )
        } catch {
            let message = (error as? AudioCaptureError)?.errorDescription ?? "无法开始录音"
            Log.shared.event(.error, .ime, "recording_start_failed", fields: [("error", message)])
            _ = machine.transition(.cancel)
            deps.panel.showError(message: "\(message)，请从菜单打开设置授权", canRetry: false, timings: timings())
            return
        }

        recordStartTime = deps.now()
        deps.ducker.startDuck(ratio: Float(snapshot.general.duckRatio), rampMs: Double(snapshot.general.duckRampMs))
        Log.shared.event(.info, .ime, "recording_started", fields: [("trigger", snapshot.general.trigger)])
        startTicker()
        startPartialLoop(snapshot: snapshot, language: snapshot.asr.language.isEmpty ? snapshot.general.language : snapshot.asr.language)
    }

    /// The real audio engine performs setup on a background queue; failures (permission,
    /// missing device, engine start) arrive asynchronously here.
    private func handleAudioStartFailed(_ error: AudioCaptureError) {
        guard machine.state == .recording else { return }
        let message = error.errorDescription ?? "无法开始录音"
        Log.shared.event(.error, .ime, "recording_start_failed", fields: [("error", message)])
        cancelActiveWork(keepDucker: false)
        _ = machine.transition(.cancel)
        deps.panel.showError(message: "\(message)，请从菜单打开设置授权", canRetry: false, timings: timings())
    }

    // MARK: Incremental pseudo-streaming (partial preview)

    private func startPartialLoop(snapshot: ConfigSnapshot, language: String) {
        partialGeneration += 1
        partialTickerTask?.cancel()
        partialTickerTask = nil
        partialTask?.cancel()
        partialTask = nil
        let scheduler = PartialScheduler(intervalMs: snapshot.general.partialIntervalMs)
        guard scheduler.isEnabled else {
            partialScheduler = nil
            return
        }
        partialScheduler = scheduler
        let generation = partialGeneration
        let intervalMs = max(10, snapshot.general.partialIntervalMs)
        partialTickerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(intervalMs) * 1_000_000)
                guard !Task.isCancelled, let self else { return }
                self.partialTick(generation: generation, snapshot: snapshot, language: language)
            }
        }
    }

    /// Speech check + WAV assembly are CPU-heavy on long recordings; run them off the main
    /// thread so the IME event stream stays responsive.
    private nonisolated static func preparePartialWAV(pcm: [Int16], thresholdDb: Float) async -> Data? {
        guard !pcm.isEmpty, AudioMath.hasSpeech(pcm: pcm, thresholdDb: thresholdDb) else { return nil }
        return WavBuilder.build(pcm: pcm)
    }

    private nonisolated static func prepareFinalWAV(pcm: [Int16], thresholdDb: Float) async -> Data? {
        guard !pcm.isEmpty, AudioMath.hasSpeech(pcm: pcm, thresholdDb: thresholdDb) else { return nil }
        return WavBuilder.build(pcm: pcm)
    }

    private func partialTick(generation: Int, snapshot: ConfigSnapshot, language: String) {
        guard generation == partialGeneration, machine.state == .recording else { return }
        guard var scheduler = partialScheduler, scheduler.tick(nowMs: recordingElapsedMs) else { return }
        partialScheduler = scheduler
        let pcm = deps.audio.snapshotPCM()
        guard !pcm.isEmpty else {
            partialScheduler?.requestFinished()
            return
        }
        let thresholdDb = Float(snapshot.general.silenceDb)
        partialTask?.cancel()
        partialTask = Task { @MainActor [weak self] in
            defer {
                if let self, generation == self.partialGeneration {
                    self.partialScheduler?.requestFinished()
                }
            }
            guard let self else { return }
            do {
                // Pure silence must never be uploaded: partial ASR would echo hallucinated
                // filler text into the live preview while the user holds the key silently.
                guard let wav = await Self.preparePartialWAV(pcm: pcm, thresholdDb: thresholdDb) else { return }
                guard !Task.isCancelled, generation == self.partialGeneration,
                      self.machine.state == .recording else { return }
                let text = try await self.deps.asr.transcribe(wav: wav, config: snapshot.asr, language: language)
                guard !Task.isCancelled, generation == self.partialGeneration,
                      self.machine.state == .recording else { return }
                let display = self.deps.replacer.apply(text, stage: .asr)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !display.isEmpty else { return }
                self.streaming.ingest(transcript: display, atMs: self.recordingElapsedMs)
                self.partialText = self.streaming.remainingRaw
                self.refreshRecordingPanel()
                self.maybeStartStreamingPolish(snapshot: snapshot)
            } catch {
                // Partial failures are silent; only the live preview is affected.
                if !Task.isCancelled {
                    let code = (error as? AsrError)?.logName ?? "error"
                    Log.shared.event(.debug, .asr, "partial_failed", fields: [("code", code)])
                }
            }
        }
    }

    /// Invalidates any in-flight partial request and stops the partial ticker.
    private func stopPartialLoop() {
        partialGeneration += 1
        partialTickerTask?.cancel()
        partialTickerTask = nil
        partialTask?.cancel()
        partialTask = nil
        partialScheduler = nil
    }

    /// Maps dBFS (-60...0) to the panel meter's 0...1 range.
    static func normalizedLevel(_ db: Float) -> Float {
        let floor: Float = -60
        return max(0, min(1, (db - floor) / -floor))
    }

    private func handleLevel(_ level: Float) {
        currentLevel = level
        guard machine.state == .recording else { return }
        // The audio thread fires ~47 times per second; panel updates are coalesced in `tick()`
        // (20 fps) so the main thread is never flooded by redraws while recording.
        let elapsed = recordingElapsedMs
        if silenceGate?.update(db: level, nowMs: elapsed) == true {
            finishRecording(reason: "silence")
        }
    }

    /// Quantizes the continuous level to the meter's 8 segments so unchanged frames do not
    /// trigger text/window redraws at the 20 Hz tick rate.
    static func quantizedPanelLevel(_ db: Float) -> Float {
        let normalized = normalizedLevel(db)
        return (normalized * Float(PanelControls.segmentCount)).rounded(.down) / Float(PanelControls.segmentCount)
    }

    private func refreshRecordingPanel() {
        guard machine.state == .recording else { return }
        let display = streaming.display
        deps.panel.updateRecording(
            level: Self.quantizedPanelLevel(currentLevel),
            duration: recordingElapsedMs / 1000.0,
            prefix: retainedPrefixText,
            optimized: display.optimized,
            pending: display.pending
        )
    }

    private func startTicker() {
        tickerTask?.cancel()
        tickerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
    }

    private func tick() {
        guard machine.state == .recording else { return }
        let elapsed = recordingElapsedMs
        refreshRecordingPanel()
        maybeStartStreamingPolish(snapshot: currentConfig)
        let maxMs = Double(currentConfig.general.maxDurationS) * 1000.0
        if elapsed >= maxMs {
            finishRecording(reason: "max_duration")
        }
    }

    // MARK: Recording end → ASR

    private func finishRecording(reason: String) {
        guard machine.state == .recording else { return }
        tickerTask?.cancel()
        tickerTask = nil
        stopPartialLoop()
        stopStreamingPolish()
        Signposts.shared.event("release")
        let result = deps.audio.stop()
        currentRecording = result
        lastRecordingDuration = result.durationMs / 1000.0
        deps.ducker.stopDuck()
        Log.shared.event(.info, .audio, "recording_stopped", fields: [
            ("duration_ms", String(format: "%.0f", result.durationMs)),
            ("bytes", String(result.bytes)),
            ("reason", reason),
        ])
        guard case .success = machine.transition(.release) else { return }
        streaming.endLive()
        asrMs = nil
        llmFirstTokenMs = nil
        llmTotalMs = nil
        let snapshot = currentConfig
        let language = snapshot.asr.language.isEmpty ? snapshot.general.language : snapshot.asr.language
        deps.panel.showTranscribing(asr: transcribingDisplayText, timings: timings())
        startFinalASR(language: language, autoRetries: 1)
    }

    private func startFinalASR(language: String, autoRetries: Int) {
        asrTask?.cancel()
        let recording = currentRecording
        let snapshot = currentConfig
        let startedAt = deps.now()
        asrTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performFinalASR(
                recording: recording,
                snapshot: snapshot,
                language: language,
                autoRetries: autoRetries,
                startedAt: startedAt
            )
        }
    }

    private func performFinalASR(
        recording: AudioRecordingResult?,
        snapshot: ConfigSnapshot,
        language: String,
        autoRetries: Int,
        startedAt: Double
    ) async {
        guard let recording else {
            failASR(.emptyResult, allowManualRetry: false)
            return
        }
        let thresholdDb = Float(snapshot.general.silenceDb)
        let wav: Data? = await Self.prepareFinalWAV(pcm: recording.pcm, thresholdDb: thresholdDb)
        if Task.isCancelled { return }
        guard let wav else {
            Log.shared.event(.info, .asr, "asr_skipped_silence", fields: [
                ("duration_ms", String(format: "%.0f", recording.durationMs)),
            ])
            failASR(.emptyResult, allowManualRetry: false)
            return
        }
        var attempt = 0
        while true {
            if Task.isCancelled { return }
            Log.shared.event(.info, .asr, "asr_request", fields: [
                ("model", snapshot.asr.model),
                ("attempt", String(attempt + 1)),
                ("bytes", String(wav.count)),
            ])
            let requestStart = deps.now()
            let signpost = Signposts.shared.begin("asr")
            do {
                let text = try await deps.asr.transcribe(wav: wav, config: snapshot.asr, language: language)
                if Task.isCancelled { return }
                let ms = (deps.now() - requestStart) * 1000.0
                let replaced = deps.replacer.apply(text, stage: .asr).trimmingCharacters(in: .whitespacesAndNewlines)
                if replaced.isEmpty { throw AsrError.emptyResult }
                let committed = streaming.committedSegments
                let remainder = StreamingPolishState.remainder(of: replaced, committed: committed)
                Signposts.shared.event("asr_first_char")
                Signposts.shared.end("asr", signpost)
                guard machine.state == .transcribing else { return }
                asrMs = ms
                if remainder.isEmpty && !committed.isEmpty {
                    Log.shared.event(.info, .asr, "asr_final", fields: [
                        ("chars", "0"),
                        ("ms", String(format: "%.0f", ms)),
                    ])
                    finishPartiallyCommittedSession()
                    return
                }
                rawAsr = remainder
                Log.shared.event(.info, .asr, "asr_final", fields: [
                    ("chars", String(remainder.count)),
                    ("ms", String(format: "%.0f", ms)),
                ])
                beginPolishingOrReady(snapshot: snapshot)
                return
            } catch is CancellationError {
                return
            } catch let error as AsrError where error == .cancelled {
                return
            } catch let error as AsrError {
                if Task.isCancelled { return }
                if attempt < autoRetries && error.isRetryable {
                    attempt += 1
                    Log.shared.event(.warn, .asr, "asr_retry", fields: [("reason", error.logName), ("attempt", String(attempt + 1))])
                    continue
                }
                let ms = (deps.now() - startedAt) * 1000.0
                Log.shared.event(.error, .asr, "asr_failed", fields: [
                    ("code", error.logName),
                    ("ms", String(format: "%.0f", ms)),
                ])
                failASR(error, allowManualRetry: error.isRetryable && !manualRetryUsed)
                return
            } catch {
                if Task.isCancelled { return }
                Log.shared.event(.error, .asr, "asr_failed", fields: [("code", "unexpected")])
                failASR(.network(error.localizedDescription), allowManualRetry: !manualRetryUsed)
                return
            }
        }
    }

    private func failASR(_ error: AsrError, allowManualRetry: Bool) {
        guard machine.state == .transcribing else { return }
        let event: StateEvent = error == .emptyResult ? .asrEmpty : .asrFailed
        guard case .success = machine.transition(event) else { return }
        lastFailureMessage = error.userMessage
        canRetryFromFailed = allowManualRetry && currentRecording != nil
        if !canRetryFromFailed {
            currentRecording = nil
        }
        deps.panel.showError(message: error.userMessage, canRetry: canRetryFromFailed, timings: timings())
    }

    /// Manual retry (`R`) from the failed state: one more ASR request reusing the in-memory audio.
    func retry() {
        guard machine.state == .failed, canRetryFromFailed, !manualRetryUsed, currentRecording != nil else { return }
        manualRetryUsed = true
        guard case .success = machine.transition(.retry) else { return }
        canRetryFromFailed = false
        lastFailureMessage = nil
        asrMs = nil
        let snapshot = currentConfig
        let language = snapshot.asr.language.isEmpty ? snapshot.general.language : snapshot.asr.language
        deps.panel.showTranscribing(asr: transcribingDisplayText, timings: timings())
        startFinalASR(language: language, autoRetries: 0)
    }

    private var transcribingDisplayText: String {
        TextJoiner.join([retainedPrefixText, partialText])
    }

    /// Captures what the panel was showing before a new Shift-triggered recording starts.
    private func carryOverTextForNewRecording() -> RetainedText? {
        switch machine.state {
        case .ready:
            let text = finalText.isEmpty ? rawAsr : finalText
            guard !text.isEmpty else { return nil }
            return RetainedText(raw: rawAsr.isEmpty ? text : rawAsr, text: text)
        case .polishing:
            let polished = polishedText ?? ""
            let text = polished.isEmpty ? rawAsr : polished
            guard !text.isEmpty else { return nil }
            return RetainedText(raw: rawAsr.isEmpty ? text : rawAsr, text: text)
        case .transcribing:
            let text = TextJoiner.join([retainedPrefixText, partialText])
            guard !text.isEmpty else { return nil }
            let raw = TextJoiner.join([retained?.raw ?? "", partialText])
            return RetainedText(raw: raw, text: text)
        case .failed:
            // Keep both the earlier uncommitted text (prefix) and anything the failed
            // recording had already previewed, so a re-press never wipes visible text.
            let partial = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = TextJoiner.join([retainedPrefixText, partial])
            guard !text.isEmpty else { return nil }
            let raw = TextJoiner.join([retained?.raw ?? "", partial])
            return RetainedText(raw: raw, text: text)
        case .idle, .recording:
            return nil
        }
    }

    // MARK: Live streaming LLM polish (during recording)

    private func streamingPolishAvailable(snapshot: ConfigSnapshot) -> Bool {
        guard deps.llm != nil else { return false }
        // Only the `live` tier polishes while recording; `final` waits for a single call
        // after release and `off` never contacts the LLM.
        return snapshot.llm.mode == .live && snapshot.llm.isConfigured()
    }

    /// Starts at most one in-flight LLM request for the whole uncommitted raw transcript.
    /// Repeated partial updates coalesce into the next request (throttled by `LivePolishPolicy`),
    /// so continuous speech never fires a storm of LLM requests.
    private func maybeStartStreamingPolish(snapshot: ConfigSnapshot? = nil) {
        guard machine.state == .recording, streamingPolishTask == nil else { return }
        let snapshot = snapshot ?? currentConfig
        guard let llm = deps.llm, streamingPolishAvailable(snapshot: snapshot) else { return }
        let now = recordingElapsedMs
        guard let raw = streaming.nextRequest(nowMs: now) else { return }
        streaming.markRequestStarted(raw: raw, atMs: now)
        streamingGeneration += 1
        let generation = streamingGeneration
        streamingPolishTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performStreamingPolish(
                requestRaw: raw,
                generation: generation,
                snapshot: snapshot,
                llm: llm
            )
        }
    }

    private func performStreamingPolish(
        requestRaw: String,
        generation: Int,
        snapshot: ConfigSnapshot,
        llm: LlmPolishing
    ) async {
        Log.shared.event(.info, .llm, "streaming_llm_request", fields: [
            ("model", snapshot.llm.model),
            ("chars", String(requestRaw.count)),
        ])
        do {
            // Every request carries the full pre-optimization raw transcript so earlier
            // optimized text can be revised if the raw wording changed.
            let returned = try await llm.polish(
                text: requestRaw,
                config: snapshot.llm,
                dictionary: snapshot.replacements.dictionaryTerms,
                onDelta: { _ in }
            )
            guard !Task.isCancelled, generation == streamingGeneration, machine.state == .recording else {
                if generation == streamingGeneration { streamingPolishTask = nil }
                return
            }
            let trimmed = returned.trimmingCharacters(in: .whitespacesAndNewlines)
            var polished = deps.replacer.apply(trimmed, stage: .llm).trimmingCharacters(in: .whitespacesAndNewlines)
            if polished.isEmpty || Self.isPunctuationOnly(polished) {
                polished = requestRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let applied = streaming.applyResult(requestRaw: requestRaw, text: polished)
            if !applied {
                Log.shared.event(.debug, .llm, "streaming_llm_stale", fields: [
                    ("chars", String(requestRaw.count)),
                ])
            }
            streamingPolishTask = nil
            refreshRecordingPanel()
            maybeStartStreamingPolish(snapshot: currentConfig)
        } catch let error as LlmError where error == .cancelled {
            if generation == streamingGeneration { streamingPolishTask = nil }
        } catch is CancellationError {
            if generation == streamingGeneration { streamingPolishTask = nil }
        } catch {
            guard !Task.isCancelled, generation == streamingGeneration else { return }
            streamingPolishTask = nil
            guard machine.state == .recording else { return }
            let code = (error as? LlmError)?.logName ?? "unexpected"
            Log.shared.event(.error, .llm, "streaming_llm_failed", fields: [("code", code)])
            streaming.markFailed()
            refreshRecordingPanel()
        }
    }

    private func stopStreamingPolish() {
        streamingGeneration += 1
        streamingPolishTask?.cancel()
        streamingPolishTask = nil
    }

    private func finishPartiallyCommittedSession() {
        guard machine.state == .transcribing else { return }
        _ = machine.transition(.cancel)
        deps.panel.hide()
        clearSession()
        Log.shared.event(.info, .ime, "session_completed_partial_commit")
    }

    // MARK: LLM polish

    private func beginPolishingOrReady(snapshot: ConfigSnapshot) {
        let newText = rawAsr
        let carried = retained
        let carriedText = carried?.text ?? ""
        let combinedRaw = TextJoiner.join([carried?.raw ?? "", newText])
        rawAsr = combinedRaw
        retained = nil
        if let llm = deps.llm, snapshot.llm.mode != .off, snapshot.llm.isConfigured() {
            guard case .success = machine.transition(.asrFinal(polish: true)) else { return }
            polishedText = nil
            deps.panel.showReady(asr: combinedRaw, polished: nil, polishFailed: false, timings: timings())
            polishTask?.cancel()
            let startedAt = deps.now()
            polishTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.performPolish(
                    asrText: newText,
                    prefixText: carriedText,
                    combinedRaw: combinedRaw,
                    snapshot: snapshot,
                    llm: llm,
                    startedAt: startedAt
                )
            }
        } else {
            guard case .success = machine.transition(.asrFinal(polish: false)) else { return }
            let replaced = deps.replacer.apply(newText, stage: .llm).trimmingCharacters(in: .whitespacesAndNewlines)
            let newFinal = replaced.isEmpty ? newText : replaced
            let final = TextJoiner.join([carriedText, newFinal])
            polishedText = final
            finalText = final
            let reason: String
            if deps.llm == nil { reason = "no_client" }
            else if snapshot.llm.mode == .off { reason = "disabled" }
            else { reason = "not_configured" }
            Log.shared.event(.info, .llm, "llm_skipped", fields: [("reason", reason)])
            deps.panel.showReady(asr: combinedRaw, polished: final, polishFailed: false, timings: timings())
        }
    }

    private func performPolish(
        asrText: String,
        prefixText: String,
        combinedRaw: String,
        snapshot: ConfigSnapshot,
        llm: LlmPolishing,
        startedAt: Double
    ) async {
        Log.shared.event(.info, .llm, "llm_request", fields: [("model", snapshot.llm.model)])
        let signpost = Signposts.shared.begin("llm")
        var firstTokenRecorded = false
        var streamed = ""
        do {
            let returned = try await llm.polish(
                text: asrText,
                config: snapshot.llm,
                dictionary: snapshot.replacements.dictionaryTerms,
                onDelta: { [weak self] delta in
                    guard let self else { return }
                    if !firstTokenRecorded {
                        firstTokenRecorded = true
                        let firstMs = (self.deps.now() - startedAt) * 1000.0
                        self.llmFirstTokenMs = firstMs
                        Signposts.shared.event("llm_first_token")
                        Log.shared.event(.info, .llm, "llm_first_token", fields: [("ms", String(format: "%.0f", firstMs))])
                    }
                    streamed += delta
                    guard self.machine.state == .polishing else { return }
                    let displayNew = self.deps.replacer.apply(streamed, stage: .llm).trimmingCharacters(in: .whitespacesAndNewlines)
                    let combined = TextJoiner.join([prefixText, displayNew])
                    let shownPolished: String?
                    if displayNew.isEmpty {
                        shownPolished = prefixText.isEmpty ? nil : prefixText
                    } else {
                        shownPolished = combined
                    }
                    self.polishedText = shownPolished ?? ""
                    self.deps.panel.showReady(
                        asr: combinedRaw,
                        polished: shownPolished,
                        polishFailed: false,
                        timings: self.timings()
                    )
                }
            )
            if Task.isCancelled { return }
            guard machine.state == .polishing else { return }
            Signposts.shared.end("llm", signpost)
            let totalMs = (deps.now() - startedAt) * 1000.0
            llmTotalMs = totalMs
            let raw = returned.trimmingCharacters(in: .whitespacesAndNewlines)
            let source = raw.isEmpty ? streamed.trimmingCharacters(in: .whitespacesAndNewlines) : raw
            var polishedNew = deps.replacer.apply(source, stage: .llm).trimmingCharacters(in: .whitespacesAndNewlines)
            if polishedNew.isEmpty || Self.isPunctuationOnly(polishedNew) {
                polishedNew = asrText
            }
            let polished = TextJoiner.join([prefixText, polishedNew])
            polishedText = polished
            finalText = polished
            Log.shared.event(.info, .llm, "llm_final", fields: [
                ("chars", String(polished.count)),
                ("ms", String(format: "%.0f", totalMs)),
            ])
            guard case .success = machine.transition(.llmFinished) else { return }
            deps.panel.showReady(asr: combinedRaw, polished: polished, polishFailed: false, timings: timings())
        } catch let error as LlmError where error == .cancelled {
            return
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            guard machine.state == .polishing else { return }
            let totalMs = (deps.now() - startedAt) * 1000.0
            llmTotalMs = totalMs
            let code = (error as? LlmError)?.logName ?? "unexpected"
            Log.shared.event(.error, .llm, "llm_failed", fields: [
                ("code", code),
                ("ms", String(format: "%.0f", totalMs)),
            ])
            finalText = combinedRaw
            polishedText = combinedRaw
            guard case .success = machine.transition(.llmFinished) else { return }
            deps.panel.showReady(asr: combinedRaw, polished: combinedRaw, polishFailed: true, timings: timings())
        }
    }

    static func isPunctuationOnly(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let allowed = CharacterSet.punctuationCharacters
            .union(.whitespacesAndNewlines)
            .union(.symbols)
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    // MARK: Commit / cancel

    func commitPolished() {
        guard machine.state == .ready else { return }
        let text = finalText.isEmpty ? rawAsr : finalText
        guard !text.isEmpty else {
            cancel()
            return
        }
        commit(text: text, method: "space", earlyFromPolishing: false)
    }

    /// Space during recording (live streaming polish):
    /// - when at least one segment has finished LLM polishing, insert just that highlighted
    ///   prefix and keep recording the rest;
    /// - when nothing is polished yet (LLM failed or has not caught up), insert the whole
    ///   uncommitted raw transcript and end the recording.
    func commitPartialDuringRecording() {
        guard machine.state == .recording else { return }
        if let polished = streaming.takePolishedPrefix() {
            let prefix = retained?.text ?? ""
            let text = TextJoiner.join([prefix, polished.text])
            retained = nil
            Log.shared.event(.info, .ime, "partial_commit", fields: [
                ("chars", String(polished.text.count)),
                ("segments", String(polished.raws.count)),
            ])
            Log.shared.event(.info, .ime, "commit", fields: [
                ("chars", String(text.count)),
                ("method", "space_partial"),
                ("ms", "0"),
            ])
            enqueueCommit(text: text, target: deps.clientProvider())
            refreshRecordingPanel()
            maybeStartStreamingPolish(snapshot: currentConfig)
            return
        }
        let prefix = retained?.text ?? ""
        let text = TextJoiner.join([prefix, streaming.remainingRaw])
        guard !text.isEmpty else { return }
        retained = nil
        Log.shared.event(.info, .ime, "partial_commit", fields: [
            ("chars", String(text.count)),
            ("segments", "0"),
        ])
        cancelActiveWork(keepDucker: false)
        _ = machine.transition(.cancel)
        deps.panel.hide()
        clearSession()
        Log.shared.event(.info, .ime, "commit", fields: [
            ("chars", String(text.count)),
            ("method", "space_recording"),
            ("ms", "0"),
        ])
        enqueueCommit(text: text, target: deps.clientProvider())
    }

    func commitRaw() {
        guard machine.state == .ready else { return }
        let text = rawAsr
        guard !text.isEmpty else {
            cancel()
            return
        }
        commit(text: text, method: "enter", earlyFromPolishing: false)
    }

    /// Space/Enter while the LLM is still streaming: commit ASR text right away, cancel LLM.
    func commitEarlyRaw() {
        guard machine.state == .polishing else { return }
        polishTask?.cancel()
        polishTask = nil
        let text = rawAsr
        guard !text.isEmpty else {
            cancel()
            return
        }
        commit(text: text, method: "space_early", earlyFromPolishing: true)
    }

    private func commit(text: String, method: String, earlyFromPolishing: Bool) {
        if earlyFromPolishing {
            guard case .success = machine.transition(.cancel) else { return }
        } else {
            guard case .success = machine.transition(.commit) else { return }
        }
        deps.panel.hide()
        let totalMs = (asrMs ?? 0) + (llmTotalMs ?? 0)
        Log.shared.event(.info, .ime, "commit", fields: [
            ("chars", String(text.count)),
            ("method", method),
            ("ms", String(format: "%.0f", totalMs)),
        ])
        Signposts.shared.event("commit")
        stopStreamingPolish()
        streaming.reset()
        retained = nil
        rawAsr = ""
        polishedText = nil
        finalText = ""
        currentRecording = nil
        silenceGate = nil
        partialText = ""
        lastFailureMessage = nil
        canRetryFromFailed = false
        enqueueCommit(text: text, target: deps.clientProvider())
    }

    /// Serializes text insertions so a partial commit followed by another commit keeps order.
    private func enqueueCommit(text: String, target: TextInserting?) {
        let previous = commitTask
        commitTask = Task { @MainActor in
            await previous?.value
            let outcome = await TextCommitter.commit(text: text, to: target)
            if outcome.chunks == 0 {
                Log.shared.event(.warn, .ime, "commit_no_target", fields: [("chars", String(text.count))])
            }
            Log.shared.event(.debug, .ime, "commit_done", fields: [("chunks", String(outcome.chunks))])
        }
    }

    /// Esc: discard recording/result/requests and restore volume.
    func cancel() {
        cancel(logEvent: "cancelled")
    }

    /// A printable key was pressed while recording/transcribing/polishing: discard the
    /// pending dictation so the key can be delivered to the application as normal typing.
    func cancelForTyping() {
        cancel(logEvent: "cancelled_for_typing")
    }

    /// The user scrolled while holding the trigger (Shift+wheel horizontal scrolling):
    /// discard any active dictation without affecting a finished preview panel.
    func cancelForScroll() {
        switch machine.state {
        case .recording, .transcribing, .polishing:
            cancel(logEvent: "cancelled_for_scroll")
        case .idle, .ready, .failed:
            break
        }
    }

    private func cancel(logEvent: String) {
        let previous = machine.state
        cancelActiveWork(keepDucker: false)
        _ = machine.transition(.cancel)
        deps.panel.hide()
        clearSession()
        Log.shared.event(.info, .ime, logEvent, fields: [("state", previous.rawValue)])
    }

    /// Input source deactivated: cancel recording, drop any pending result, hide panel, stop requests.
    func deactivate() {
        let previous = machine.state
        cancelActiveWork(keepDucker: false)
        _ = machine.transition(.cancel)
        deps.panel.hide()
        clearSession()
        Log.shared.event(.info, .ime, "deactivated", fields: [("state", previous.rawValue)])
    }

    /// Process termination: restore output volume synchronously and release everything.
    func processWillExit() {
        cancelActiveWork(keepDucker: true)
        deps.ducker.stopDuck()
        deps.ducker.restoreImmediately()
        _ = machine.transition(.cancel)
        deps.panel.hide()
        clearSession()
        Log.shared.event(.info, .ime, "process_will_exit")
    }

    private func cancelActiveWork(keepDucker: Bool) {
        tickerTask?.cancel()
        tickerTask = nil
        stopPartialLoop()
        if machine.state == .recording {
            deps.audio.cancel()
        }
        asrTask?.cancel()
        asrTask = nil
        polishTask?.cancel()
        polishTask = nil
        stopStreamingPolish()
        if !keepDucker {
            deps.ducker.stopDuck()
        }
    }

    private func cleanupPendingWork() {
        asrTask?.cancel()
        asrTask = nil
        polishTask?.cancel()
        polishTask = nil
        stopStreamingPolish()
    }

    private func clearSession() {
        stopStreamingPolish()
        streaming.reset()
        retained = nil
        partialText = ""
        currentLevel = 0
        rawAsr = ""
        polishedText = nil
        finalText = ""
        asrMs = nil
        llmFirstTokenMs = nil
        llmTotalMs = nil
        currentRecording = nil
        silenceGate = nil
        lastFailureMessage = nil
        canRetryFromFailed = false
        manualRetryUsed = false
    }

    /// Awaits the currently spawned ASR / polish / commit work (used by tests and the flow selftest).
    func waitForCurrentWork() async {
        if let task = partialTask { await task.value }
        if let task = streamingPolishTask { await task.value }
        if let task = asrTask { await task.value }
        if let task = polishTask { await task.value }
        if let task = commitTask { await task.value }
    }
}
