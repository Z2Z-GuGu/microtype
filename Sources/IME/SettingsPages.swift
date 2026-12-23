import AppKit
import AVFoundation

@MainActor
protocol SettingsPageController: AnyObject {
    var view: NSView { get }
    func reload(from snapshot: ConfigSnapshot)
    func save()
}

let allTriggerOptions: [String] = [
    "shift", "right_option", "fn",
    "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12",
]

// MARK: - General

@MainActor
final class GeneralPageController: NSObject, SettingsPageController {
    private let form = SettingsForm()
    var view: NSView { form.view }

    private let triggerPopup: NSPopUpButton
    private let holdField: NSTextField
    private let settingsKeyField: NSTextField
    private let commitKeyField: NSTextField
    private let cancelKeyField: NSTextField
    private let silenceMsField: NSTextField
    private let silenceDbField: NSTextField
    private let maxDurationField: NSTextField
    private let inputDevicePopup: NSPopUpButton
    private var inputDeviceUIDs: [String] = []
    private let languageField: NSTextField
    private let partialIntervalField: NSTextField
    private let duckRatioField: NSTextField
    private let duckRampField: NSTextField
    private let statusLabel = NSTextField(labelWithString: "")

    override init() {
        triggerPopup = form.popup(allTriggerOptions, selected: "shift", x: 140, y: 16, width: 150)
        holdField = form.field("250", x: 140, y: 48, width: 100)
        settingsKeyField = form.field("v", x: 140, y: 80, width: 100)
        commitKeyField = form.field("space", x: 140, y: 112, width: 100)
        cancelKeyField = form.field("escape", x: 140, y: 144, width: 100)
        silenceMsField = form.field("1200", x: 140, y: 176, width: 100)
        silenceDbField = form.field("-45", x: 140, y: 208, width: 100)
        maxDurationField = form.field("60", x: 140, y: 240, width: 100)

        inputDevicePopup = form.popup([], selected: "", x: 420, y: 14, width: 100)
        languageField = form.field("zh", x: 420, y: 48, width: 100)
        partialIntervalField = form.field("900", x: 420, y: 80, width: 100)
        duckRatioField = form.field("0.2", x: 420, y: 112, width: 100)
        duckRampField = form.field("500", x: 420, y: 144, width: 100)

        super.init()
        form.label("触发键", x: 16, y: 19, width: 116)
        form.label("长按阈值 (ms)", x: 16, y: 51, width: 116)
        form.label("设置键", x: 16, y: 83, width: 116)
        form.label("提交键", x: 16, y: 115, width: 116)
        form.label("取消键", x: 16, y: 147, width: 116)
        form.label("静音阈值 (ms)", x: 16, y: 179, width: 116)
        form.label("静音门限 (dBFS)", x: 16, y: 211, width: 116)
        form.label("最长录音 (s)", x: 16, y: 243, width: 116)

        form.label("输入设备", x: 292, y: 19, width: 120)
        form.label("识别语言", x: 292, y: 51, width: 120)
        form.label("预览间隔 (ms)", x: 292, y: 83, width: 120)
        form.label("闪避倍率 (0~1)", x: 292, y: 115, width: 120)
        form.label("闪避时长 (ms)", x: 292, y: 147, width: 120)

        statusLabel.frame = NSRect(x: 100, y: 306, width: 420, height: 20)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        form.view.addSubview(statusLabel)
        form.button("保存", x: 16, y: 304, width: 72, action: { [weak self] in self?.save() })
    }

    func reload(from snapshot: ConfigSnapshot) {
        let g = snapshot.general
        triggerPopup.selectItem(withTitle: g.trigger)
        if triggerPopup.selectedItem == nil, let index = triggerPopup.itemTitles.firstIndex(of: g.trigger) {
            triggerPopup.selectItem(at: index)
        }
        holdField.stringValue = String(g.holdMs)
        settingsKeyField.stringValue = g.settingsKey
        commitKeyField.stringValue = g.commitKey
        cancelKeyField.stringValue = g.cancelKey
        silenceMsField.stringValue = String(g.silenceMs)
        silenceDbField.stringValue = String(g.silenceDb)
        maxDurationField.stringValue = String(g.maxDurationS)
        reloadInputDevices(selectedUID: g.inputDevice)
        languageField.stringValue = g.language
        partialIntervalField.stringValue = String(g.partialIntervalMs)
        duckRatioField.stringValue = String(g.duckRatio)
        duckRampField.stringValue = String(g.duckRampMs)
        showSettingsStatus(statusLabel, message: "", isError: false)
    }

    private func collect() throws -> GeneralConfig {
        var config = GeneralConfig()
        config.trigger = triggerPopup.titleOfSelectedItem ?? "shift"
        config.holdMs = try requireInt(holdField, "长按阈值", min: 20, max: 5_000)
        config.settingsKey = settingsKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !config.settingsKey.isEmpty else { throw SettingsValidationError(message: "设置键不能为空") }
        config.commitKey = commitKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        config.cancelKey = cancelKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        config.silenceMs = try requireInt(silenceMsField, "静音阈值", min: 0, max: 60_000)
        config.silenceDb = try requireDouble(silenceDbField, "静音门限", min: -120, max: 0)
        config.maxDurationS = try requireInt(maxDurationField, "最长录音", min: 1, max: 600)
        let deviceIndex = inputDevicePopup.indexOfSelectedItem
        config.inputDevice = (deviceIndex >= 0 && deviceIndex < inputDeviceUIDs.count) ? inputDeviceUIDs[deviceIndex] : ""
        config.language = languageField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        config.partialIntervalMs = try requireInt(partialIntervalField, "预览间隔", min: 0, max: 60_000)
        config.duckRatio = try requireDouble(duckRatioField, "闪避倍率", min: 0, max: 1)
        config.duckRampMs = try requireInt(duckRampField, "闪避时长", min: 0, max: 5_000)
        return config
    }

    private func reloadInputDevices(selectedUID: String) {
        let choices = InputDeviceMenu.choices(devices: AudioDevices.listInputDevices(), selectedUID: selectedUID)
        inputDeviceUIDs = choices.map(\.uid)
        inputDevicePopup.removeAllItems()
        inputDevicePopup.addItems(withTitles: choices.map(\.title))
        inputDevicePopup.selectItem(at: InputDeviceMenu.selectedIndex(choices: choices, uid: selectedUID))
    }

    func save() {
        guard let original = SettingsIO.readText(.general) else {
            showSettingsStatus(statusLabel, message: "读取 general.toml 失败", isError: true)
            return
        }
        guard let old = ConfigCodec.parseGeneral(original).value else {
            showSettingsStatus(statusLabel, message: "现有 general.toml 解析失败，请先修复", isError: true)
            return
        }
        do {
            let updated = try collect()
            let text = SettingsWriteback.updateGeneral(original: original, old: old, new: updated)
            try SettingsIO.writeText(.general, text)
            showSettingsStatus(statusLabel, message: "已保存", isError: false)
            Log.shared.event(.info, .config, "settings_saved", fields: [("file", "general.toml")])
        } catch let error as SettingsValidationError {
            showSettingsStatus(statusLabel, message: error.message, isError: true)
        } catch {
            showSettingsStatus(statusLabel, message: "写入失败：\(error.localizedDescription)", isError: true)
        }
    }
}

// MARK: - ASR

@MainActor
final class AsrPageController: NSObject, SettingsPageController {
    private let form = SettingsForm()
    var view: NSView { form.view }

    private let baseUrlField: NSTextField
    private let modelField: NSTextField
    private let apiKeyField: NSTextField
    private let apiKeyEnvField: NSTextField
    private let languageField: NSTextField
    private let timeoutField: NSTextField
    private let statusLabel = NSTextField(labelWithString: "")
    private let testStatus = NSTextField(labelWithString: "")
    private(set) var isTesting = false

    override init() {
        baseUrlField = form.field("https://api.openai.com/v1", x: 130, y: 18, width: 360)
        modelField = form.field("whisper-1", x: 130, y: 50, width: 200)
        apiKeyField = form.field("", x: 130, y: 82, width: 360, secure: true)
        apiKeyEnvField = form.field("", x: 130, y: 114, width: 200)
        languageField = form.field("zh", x: 130, y: 146, width: 100)
        timeoutField = form.field("60", x: 130, y: 178, width: 100)

        super.init()
        form.label("Base URL", x: 16, y: 21, width: 106)
        form.label("Model", x: 16, y: 53, width: 106)
        form.label("API Key", x: 16, y: 85, width: 106)
        form.label("Key 环境变量", x: 16, y: 117, width: 106)
        form.label("语言", x: 16, y: 149, width: 106)
        form.label("超时 (s)", x: 16, y: 181, width: 106)

        testStatus.frame = NSRect(x: 16, y: 214, width: 504, height: 36)
        testStatus.font = .systemFont(ofSize: 11)
        testStatus.textColor = .secondaryLabelColor
        testStatus.maximumNumberOfLines = 2
        testStatus.lineBreakMode = .byTruncatingTail
        form.view.addSubview(testStatus)
        statusLabel.frame = NSRect(x: 100, y: 306, width: 420, height: 20)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        form.view.addSubview(statusLabel)
        form.button("保存", x: 16, y: 304, width: 72, action: { [weak self] in self?.save() })
        form.button("测试", x: 426, y: 304, width: 90, action: { [weak self] in self?.runTest() })
    }

    func reload(from snapshot: ConfigSnapshot) {
        let a = snapshot.asr
        baseUrlField.stringValue = a.baseUrl
        modelField.stringValue = a.model
        apiKeyField.stringValue = a.apiKey
        apiKeyEnvField.stringValue = a.apiKeyEnv
        languageField.stringValue = a.language
        timeoutField.stringValue = String(a.timeoutS)
        showSettingsStatus(statusLabel, message: "", isError: false)
    }

    private func collect() throws -> AsrConfig {
        var config = AsrConfig()
        config.baseUrl = baseUrlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        config.model = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        config.apiKey = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        config.apiKeyEnv = apiKeyEnvField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        config.language = languageField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        config.timeoutS = try requireDouble(timeoutField, "超时", min: 1, max: 600)
        return config
    }

    func save() {
        guard let original = SettingsIO.readText(.asr) else {
            showSettingsStatus(statusLabel, message: "读取 asr.toml 失败", isError: true)
            return
        }
        guard let old = ConfigCodec.parseAsr(original).value else {
            showSettingsStatus(statusLabel, message: "现有 asr.toml 解析失败，请先修复", isError: true)
            return
        }
        do {
            let updated = try collect()
            let text = SettingsWriteback.updateAsr(original: original, old: old, new: updated)
            try SettingsIO.writeText(.asr, text)
            showSettingsStatus(statusLabel, message: "已保存", isError: false)
            Log.shared.event(.info, .config, "settings_saved", fields: [("file", "asr.toml")])
        } catch let error as SettingsValidationError {
            showSettingsStatus(statusLabel, message: error.message, isError: true)
        } catch {
            showSettingsStatus(statusLabel, message: "写入失败：\(error.localizedDescription)", isError: true)
        }
    }

    /// Records 2 seconds from the current input device and sends one real ASR request.
    func runTest() {
        guard !isTesting else { return }
        let config: AsrConfig
        do {
            config = try collect()
        } catch let error as SettingsValidationError {
            testStatus.stringValue = error.message
            testStatus.textColor = .systemRed
            return
        } catch {
            return
        }
        guard config.isConfigured() else {
            testStatus.stringValue = "未配置 API Key（或仍为占位符 sk-...）"
            testStatus.textColor = .systemRed
            return
        }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        guard mic == .authorized else {
            testStatus.stringValue = "麦克风未授权，无法录音测试"
            testStatus.textColor = .systemRed
            return
        }
        let general = SettingsIO.loadSnapshot().general
        let engine = AudioCaptureEngine()
        do {
            try engine.start(
                config: general,
                onLevel: { _ in },
                onLimitReached: {},
                onStartFailed: { [weak self] error in
                    guard let self else { return }
                    let message = error.errorDescription ?? "无法开始录音"
                    self.isTesting = false
                    self.testStatus.stringValue = "录音失败：\(message)"
                    self.testStatus.textColor = .systemRed
                }
            )
        } catch {
            let message = (error as? AudioCaptureError)?.errorDescription ?? error.localizedDescription
            testStatus.stringValue = "录音失败：\(message)"
            testStatus.textColor = .systemRed
            return
        }
        isTesting = true
        testStatus.stringValue = "录音中 2s…"
        testStatus.textColor = .secondaryLabelColor
        let language = config.language.isEmpty ? general.language : config.language
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard self.isTesting else { return }
            self.isTesting = false
            let recording = engine.stop()
            guard !recording.pcm.isEmpty else {
                self.testStatus.stringValue = "未采集到音频"
                self.testStatus.textColor = .systemRed
                return
            }
            let threshold = Float(general.silenceDb)
            let wav: Data? = await Task.detached(priority: .userInitiated) {
                guard AudioMath.hasSpeech(pcm: recording.pcm, thresholdDb: threshold) else { return nil }
                return WavBuilder.build(pcm: recording.pcm)
            }.value
            guard let wav else {
                self.testStatus.stringValue = "未检测到说话声，未发送给 ASR"
                self.testStatus.textColor = .systemRed
                return
            }
            let started = Date()
            do {
                let text = try await OpenAiCompatAsr().transcribe(wav: wav, config: config, language: language)
                let ms = Date().timeIntervalSince(started) * 1000.0
                self.testStatus.stringValue = String(format: "HTTP 200 · %.0fms · %@", ms, text)
                self.testStatus.textColor = .secondaryLabelColor
            } catch let error as AsrError {
                self.testStatus.stringValue = "失败 \(error.logName)：\(error.userMessage)"
                self.testStatus.textColor = .systemRed
            } catch {
                self.testStatus.stringValue = "失败：\(error.localizedDescription)"
                self.testStatus.textColor = .systemRed
            }
        }
    }
}

// MARK: - LLM

@MainActor
private final class FirstTokenRecorder {
    var ms: Double?
}

@MainActor
final class LlmPageController: NSObject, SettingsPageController {
    private let form = SettingsForm()
    var view: NSView { form.view }

    private let modePopup: NSPopUpButton
    private let baseUrlField: NSTextField
    private let modelField: NSTextField
    private let apiKeyField: NSTextField
    private let apiKeyEnvField: NSTextField
    private let temperatureField: NSTextField
    private let maxTokensField: NSTextField
    private let firstTimeoutField: NSTextField
    private let totalTimeoutField: NSTextField
    private let stylePopup: NSPopUpButton
    private let customPromptField: NSTextField
    private let translateField: NSTextField
    private let statusLabel = NSTextField(labelWithString: "")
    private let testStatus = NSTextField(labelWithString: "")
    private(set) var isTesting = false

    override init() {
        let modeTitles = LlmMode.allCases.map(\.title)
        modePopup = form.popup(modeTitles, selected: LlmMode.finalOnly.title, x: 130, y: 14, width: 392)
        baseUrlField = form.field("", x: 130, y: 46, width: 170)
        modelField = form.field("", x: 130, y: 78, width: 170)
        apiKeyField = form.field("", x: 130, y: 110, width: 170, secure: true)
        apiKeyEnvField = form.field("", x: 130, y: 142, width: 170)
        temperatureField = form.field("", x: 130, y: 174, width: 80, placeholder: "留空不发送")
        maxTokensField = form.field("1024", x: 130, y: 206, width: 80)

        firstTimeoutField = form.field("8", x: 420, y: 46, width: 70)
        totalTimeoutField = form.field("30", x: 420, y: 78, width: 70)
        stylePopup = form.popup(["natural", "concise", "formal", "custom"], selected: "natural", x: 420, y: 108, width: 100)
        translateField = form.field("", x: 420, y: 142, width: 90, placeholder: "如 en")
        customPromptField = form.field("", x: 130, y: 238, width: 380)

        super.init()
        form.label("LLM 使用方式", x: 16, y: 17, width: 106)
        form.label("Base URL", x: 16, y: 49, width: 106)
        form.label("Model", x: 16, y: 81, width: 106)
        form.label("API Key", x: 16, y: 113, width: 106)
        form.label("Key 环境变量", x: 16, y: 145, width: 106)
        form.label("temperature", x: 16, y: 177, width: 106)
        form.label("max_tokens", x: 16, y: 209, width: 106)

        form.label("首 token 超时 (s)", x: 300, y: 49, width: 114)
        form.label("总超时 (s)", x: 300, y: 81, width: 114)
        form.label("风格", x: 300, y: 111, width: 114)
        form.label("翻译成", x: 300, y: 145, width: 114)
        form.label("自定义提示词", x: 16, y: 241, width: 106)

        testStatus.frame = NSRect(x: 16, y: 264, width: 504, height: 34)
        testStatus.font = .systemFont(ofSize: 11)
        testStatus.textColor = .secondaryLabelColor
        testStatus.maximumNumberOfLines = 2
        testStatus.lineBreakMode = .byTruncatingTail
        form.view.addSubview(testStatus)
        statusLabel.frame = NSRect(x: 100, y: 306, width: 420, height: 20)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        form.view.addSubview(statusLabel)
        form.button("保存", x: 16, y: 304, width: 72, action: { [weak self] in self?.save() })
        form.button("测试", x: 426, y: 304, width: 90, action: { [weak self] in self?.runTest() })
    }

    func reload(from snapshot: ConfigSnapshot) {
        let l = snapshot.llm
        modePopup.selectItem(withTitle: l.mode.title)
        baseUrlField.stringValue = l.baseUrl
        modelField.stringValue = l.model
        apiKeyField.stringValue = l.apiKey
        apiKeyEnvField.stringValue = l.apiKeyEnv
        temperatureField.stringValue = l.temperature.map { String($0) } ?? ""
        maxTokensField.stringValue = String(l.maxTokens)
        firstTimeoutField.stringValue = String(l.firstTokenTimeoutS)
        totalTimeoutField.stringValue = String(l.totalTimeoutS)
        stylePopup.selectItem(withTitle: l.style)
        customPromptField.stringValue = l.customPrompt
        translateField.stringValue = l.translateTo
        showSettingsStatus(statusLabel, message: "", isError: false)
    }

    private func collect() throws -> LlmConfig {
        var config = LlmConfig()
        let modeIndex = modePopup.indexOfSelectedItem
        config.mode = LlmMode.allCases.indices.contains(modeIndex) ? LlmMode.allCases[modeIndex] : .finalOnly
        config.baseUrl = baseUrlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        config.model = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        config.apiKey = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        config.apiKeyEnv = apiKeyEnvField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        config.temperature = try requireOptionalDouble(temperatureField, "temperature")
        config.maxTokens = try requireInt(maxTokensField, "max_tokens", min: 1, max: 200_000)
        config.firstTokenTimeoutS = try requireDouble(firstTimeoutField, "首 token 超时", min: 0.1, max: 600)
        config.totalTimeoutS = try requireDouble(totalTimeoutField, "总超时", min: 0.2, max: 600)
        guard config.totalTimeoutS >= config.firstTokenTimeoutS else {
            throw SettingsValidationError(message: "总超时不能小于首 token 超时")
        }
        config.style = stylePopup.titleOfSelectedItem ?? "natural"
        config.customPrompt = String(customPromptField.stringValue.prefix(PromptBuilder.customPromptLimit))
        config.translateTo = translateField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return config
    }

    func save() {
        guard let original = SettingsIO.readText(.llm) else {
            showSettingsStatus(statusLabel, message: "读取 llm.toml 失败", isError: true)
            return
        }
        guard let old = ConfigCodec.parseLlm(original).value else {
            showSettingsStatus(statusLabel, message: "现有 llm.toml 解析失败，请先修复", isError: true)
            return
        }
        do {
            let updated = try collect()
            let text = SettingsWriteback.updateLlm(original: original, old: old, new: updated)
            try SettingsIO.writeText(.llm, text)
            showSettingsStatus(statusLabel, message: "已保存", isError: false)
            Log.shared.event(.info, .config, "settings_saved", fields: [("file", "llm.toml")])
        } catch let error as SettingsValidationError {
            showSettingsStatus(statusLabel, message: error.message, isError: true)
        } catch {
            showSettingsStatus(statusLabel, message: "写入失败：\(error.localizedDescription)", isError: true)
        }
    }

    /// Polishes a fixed sentence with the current form values and prints timings.
    func runTest() {
        guard !isTesting else { return }
        let config: LlmConfig
        do {
            config = try collect()
        } catch let error as SettingsValidationError {
            testStatus.stringValue = error.message
            testStatus.textColor = .systemRed
            return
        } catch {
            return
        }
        guard config.isConfigured() else {
            testStatus.stringValue = "LLM 已关闭或未配置 API Key（或仍为占位符 sk=...）"
            testStatus.textColor = .systemRed
            return
        }
        let sample = "呃那个我们明天上午十点开会吧"
        let dictionary = SettingsIO.loadSnapshot().replacements.dictionaryTerms
        isTesting = true
        testStatus.stringValue = "请求中…"
        testStatus.textColor = .secondaryLabelColor
        let recorder = FirstTokenRecorder()
        let clock = ProcessInfo.processInfo.systemUptime
        Task { @MainActor in
            do {
                let output = try await OpenAiCompatLlm().polish(
                    text: sample,
                    config: config,
                    dictionary: dictionary,
                    onDelta: { _ in
                        if recorder.ms == nil {
                            recorder.ms = (ProcessInfo.processInfo.systemUptime - clock) * 1000.0
                        }
                    }
                )
                let total = (ProcessInfo.processInfo.systemUptime - clock) * 1000.0
                let first = recorder.ms ?? total
                self.testStatus.stringValue = String(
                    format: "首 token %.0fms · 总 %.0fms · 输入：%@ · 输出：%@",
                    first, total, sample, output.trimmingCharacters(in: .whitespacesAndNewlines)
                )
                self.testStatus.textColor = .secondaryLabelColor
            } catch let error as LlmError {
                self.testStatus.stringValue = "失败 \(error.logName)"
                self.testStatus.textColor = .systemRed
            } catch {
                self.testStatus.stringValue = "失败：\(error.localizedDescription)"
                self.testStatus.textColor = .systemRed
            }
            self.isTesting = false
        }
    }
}

// MARK: - Replacements

@MainActor
final class RuleRowView: NSView {
    let stagePopup = NSPopUpButton()
    let modePopup = NSPopUpButton()
    let patternField = NSTextField()
    let replaceField = NSTextField()
    let caseCheck: NSButton
    let wordCheck: NSButton
    let deleteButton: NSButton
    private let onDelete: (RuleRowView) -> Void

    init(rule: ReplacementRule, onDelete: @escaping (RuleRowView) -> Void) {
        self.onDelete = onDelete
        caseCheck = NSButton(checkboxWithTitle: "区分大小写", target: nil, action: nil)
        wordCheck = NSButton(checkboxWithTitle: "全词匹配", target: nil, action: nil)
        deleteButton = ActionButton(title: "删除", frame: NSRect(x: 474, y: 4, width: 46, height: 22), handler: {})
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 56))

        stagePopup.frame = NSRect(x: 0, y: 4, width: 64, height: 24)
        stagePopup.addItems(withTitles: ["asr", "llm"])
        stagePopup.selectItem(withTitle: rule.stage)
        stagePopup.font = .systemFont(ofSize: 11)
        addSubview(stagePopup)

        modePopup.frame = NSRect(x: 68, y: 4, width: 70, height: 24)
        modePopup.addItems(withTitles: ["字面", "正则"])
        modePopup.selectItem(at: rule.regex != nil && rule.pattern == nil ? 1 : 0)
        modePopup.font = .systemFont(ofSize: 11)
        addSubview(modePopup)

        patternField.frame = NSRect(x: 142, y: 5, width: 152, height: 22)
        patternField.font = .systemFont(ofSize: 11)
        patternField.placeholderString = rule.regex != nil ? "正则表达式" : "字面文本"
        patternField.stringValue = rule.pattern ?? rule.regex ?? ""
        addSubview(patternField)

        replaceField.frame = NSRect(x: 300, y: 5, width: 168, height: 22)
        replaceField.font = .systemFont(ofSize: 11)
        replaceField.placeholderString = "替换为"
        replaceField.stringValue = rule.replace
        addSubview(replaceField)

        caseCheck.frame = NSRect(x: 0, y: 32, width: 110, height: 20)
        caseCheck.state = rule.caseSensitive ? .on : .off
        caseCheck.font = .systemFont(ofSize: 11)
        addSubview(caseCheck)

        wordCheck.frame = NSRect(x: 116, y: 32, width: 96, height: 20)
        wordCheck.state = rule.wholeWord ? .on : .off
        wordCheck.font = .systemFont(ofSize: 11)
        addSubview(wordCheck)

        deleteButton.target = self
        deleteButton.action = #selector(deleteTapped)
        addSubview(deleteButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) unsupported")
    }

    @objc private func deleteTapped() {
        onDelete(self)
    }

    func readRule() throws -> ReplacementRule {
        var rule = ReplacementRule()
        rule.stage = stagePopup.titleOfSelectedItem ?? "asr"
        rule.replace = replaceField.stringValue
        rule.caseSensitive = caseCheck.state == .on
        rule.wholeWord = wordCheck.state == .on
        let pattern = patternField.stringValue
        if modePopup.indexOfSelectedItem == 1 {
            rule.regex = pattern
        } else {
            rule.pattern = pattern
        }
        if let problem = rule.validationError() {
            throw SettingsValidationError(message: problem)
        }
        return rule
    }
}

@MainActor
final class ReplacementsPageController: NSObject, SettingsPageController {
    private let form = SettingsForm()
    var view: NSView { form.view }
    private let scrollView = NSScrollView()
    private let documentView = FlippedView(frame: .zero)
    private var rows: [RuleRowView] = []
    private let statusLabel = NSTextField(labelWithString: "")

    override init() {
        super.init()
        scrollView.frame = NSRect(x: 8, y: 8, width: 520, height: 256)
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.drawsBackground = true
        scrollView.documentView = documentView
        form.view.addSubview(scrollView)

        statusLabel.frame = NSRect(x: 100, y: 306, width: 420, height: 20)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        form.view.addSubview(statusLabel)
        form.button("保存", x: 16, y: 304, width: 72, action: { [weak self] in self?.save() })
        form.button("添加规则", x: 380, y: 304, width: 88, action: { [weak self] in self?.addEmptyRule() })
    }

    func reload(from snapshot: ConfigSnapshot) {
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        for rule in snapshot.replacements.rules {
            appendRow(RuleRowView(rule: rule, onDelete: { [weak self] row in self?.remove(row: row) }))
        }
        layoutRows()
        showSettingsStatus(statusLabel, message: "", isError: false)
    }

    private func appendRow(_ row: RuleRowView) {
        rows.append(row)
        documentView.addSubview(row)
    }

    private func layoutRows() {
        let rowHeight: CGFloat = 60
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 4, y: CGFloat(index) * rowHeight + 4, width: 520, height: 56)
        }
        let height = max(CGFloat(rows.count) * rowHeight + 8, 240)
        documentView.frame = NSRect(x: 0, y: 0, width: 508, height: height)
    }

    private func addEmptyRule() {
        let rule = ReplacementRule(stage: "asr", pattern: "", replace: "", caseSensitive: false, wholeWord: true)
        appendRow(RuleRowView(rule: rule, onDelete: { [weak self] row in self?.remove(row: row) }))
        layoutRows()
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(0, documentView.frame.height - scrollView.contentView.bounds.height)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func remove(row: RuleRowView) {
        rows.removeAll { $0 === row }
        row.removeFromSuperview()
        layoutRows()
    }

    private func collect() throws -> [ReplacementRule] {
        var rules: [ReplacementRule] = []
        for (index, row) in rows.enumerated() {
            do {
                rules.append(try row.readRule())
            } catch let error as SettingsValidationError {
                throw SettingsValidationError(message: "第 \(index + 1) 条规则：\(error.message)")
            }
        }
        return rules
    }

    func save() {
        guard let original = SettingsIO.readText(.replacements) else {
            showSettingsStatus(statusLabel, message: "读取 replacements.toml 失败", isError: true)
            return
        }
        guard let old = ConfigCodec.parseReplacements(original).value else {
            showSettingsStatus(statusLabel, message: "现有 replacements.toml 解析失败，请先修复", isError: true)
            return
        }
        do {
            let updated = try collect()
            let text = SettingsWriteback.updateReplacements(original: original, old: old.rules, new: updated)
            try SettingsIO.writeText(.replacements, text)
            showSettingsStatus(statusLabel, message: "已保存", isError: false)
            Log.shared.event(.info, .config, "settings_saved", fields: [("file", "replacements.toml")])
        } catch let error as SettingsValidationError {
            showSettingsStatus(statusLabel, message: error.message, isError: true)
        } catch {
            showSettingsStatus(statusLabel, message: "写入失败：\(error.localizedDescription)", isError: true)
        }
    }
}

// MARK: - Debug (T6.2)

@MainActor
final class DebugPageController: NSObject, SettingsPageController {
    private let form = SettingsForm()
    var view: NSView { form.view }

    private let enabledCheck: NSButton
    private let levelPopup: NSPopUpButton
    private let logDirField: NSTextField
    private let dumpHttpCheck: NSButton
    private let timingCheck: NSButton
    private let statusLabel = NSTextField(labelWithString: "")
    private let micLabel = NSTextField(labelWithString: "")
    private let monitorLabel = NSTextField(labelWithString: "")
    private let eventsTextView = NSTextView()
    private var refreshTimer: Timer?
    private var activeObserver: NSObjectProtocol?

    override init() {
        enabledCheck = form.checkbox("启用调试日志", on: false, x: 16, y: 16, width: 180)
        levelPopup = form.popup(["debug", "info", "warn", "error"], selected: "info", x: 130, y: 44, width: 100)
        logDirField = form.field("~/Library/Logs/Microtype", x: 130, y: 74, width: 170)
        dumpHttpCheck = form.checkbox("记录 HTTP 正文（已脱敏）", on: false, x: 16, y: 104, width: 260)
        timingCheck = form.checkbox("面板显示耗时", on: true, x: 16, y: 130, width: 200)

        super.init()
        form.label("日志级别", x: 16, y: 47, width: 106)
        form.label("日志目录", x: 16, y: 77, width: 106)

        form.label("权限与诊断", x: 310, y: 16, width: 180, align: .left, small: false)
        micLabel.frame = NSRect(x: 310, y: 42, width: 210, height: 18)
        micLabel.font = .systemFont(ofSize: 11)
        form.view.addSubview(micLabel)
        form.button("请求麦克风", x: 310, y: 64, width: 100, height: 22, action: { [weak self] in self?.requestMicrophone() })
        monitorLabel.frame = NSRect(x: 310, y: 92, width: 210, height: 18)
        monitorLabel.font = .systemFont(ofSize: 11)
        form.view.addSubview(monitorLabel)
        form.button("请求输入监控", x: 310, y: 114, width: 110, height: 22, action: { [weak self] in self?.requestInputMonitoring() })
        form.button("打开日志目录", x: 310, y: 140, width: 100, height: 22, action: { [weak self] in self?.openLogDirectory() })
        form.button("复制诊断信息", x: 416, y: 140, width: 100, height: 22, action: { [weak self] in self?.copyDiagnostics() })

        form.label("最近 20 条事件", x: 16, y: 162, width: 140, align: .left)
        let eventsScroll = NSScrollView(frame: NSRect(x: 16, y: 184, width: 504, height: 110))
        eventsScroll.hasVerticalScroller = true
        eventsScroll.borderType = .bezelBorder
        eventsTextView.frame = NSRect(x: 0, y: 0, width: 500, height: 108)
        eventsTextView.isEditable = false
        eventsTextView.isSelectable = true
        eventsTextView.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        eventsTextView.textColor = .labelColor
        eventsTextView.isVerticallyResizable = true
        eventsTextView.textContainer?.widthTracksTextView = true
        eventsTextView.isHorizontallyResizable = false
        eventsScroll.documentView = eventsTextView
        form.view.addSubview(eventsScroll)

        statusLabel.frame = NSRect(x: 100, y: 306, width: 420, height: 20)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        form.view.addSubview(statusLabel)
        form.button("保存", x: 16, y: 304, width: 72, action: { [weak self] in self?.save() })
    }

    func reload(from snapshot: ConfigSnapshot) {
        let d = snapshot.debug
        enabledCheck.state = d.enabled ? .on : .off
        levelPopup.selectItem(withTitle: d.level)
        logDirField.stringValue = d.logDir
        dumpHttpCheck.state = d.dumpHttp ? .on : .off
        timingCheck.state = d.panelShowsTiming ? .on : .off
        showSettingsStatus(statusLabel, message: "", isError: false)
        refreshPermissions()
        refreshEvents()
        startTimer()
    }

    private func startTimer() {
        if refreshTimer == nil {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshEvents()
                }
            }
        }
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.permissionsMayHaveChanged()
                }
            }
        }
    }

    func stopTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
            self.activeObserver = nil
        }
    }

    /// Re-checks TCC after the user returns from System Settings and re-enables hold detection
    /// as soon as Input Monitoring is granted.
    private func permissionsMayHaveChanged() {
        let wasGranted = CGPreflightListenEventAccess()
        refreshPermissions()
        if CGPreflightListenEventAccess() {
            AppRuntime.shared.refreshHoldMonitorIfActive()
            if !wasGranted {
                showSettingsStatus(statusLabel, message: "输入监控已授权，长按检测已恢复", isError: false)
            }
        }
    }

    private func collect() throws -> DebugConfig {
        var config = DebugConfig()
        config.enabled = enabledCheck.state == .on
        config.level = levelPopup.titleOfSelectedItem ?? "info"
        config.logDir = logDirField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        config.dumpHttp = dumpHttpCheck.state == .on
        config.panelShowsTiming = timingCheck.state == .on
        return config
    }

    func save() {
        guard let original = SettingsIO.readText(.debug) else {
            showSettingsStatus(statusLabel, message: "读取 debug.toml 失败", isError: true)
            return
        }
        guard let old = ConfigCodec.parseDebug(original).value else {
            showSettingsStatus(statusLabel, message: "现有 debug.toml 解析失败，请先修复", isError: true)
            return
        }
        do {
            let updated = try collect()
            let text = SettingsWriteback.updateDebug(original: original, old: old, new: updated)
            try SettingsIO.writeText(.debug, text)
            showSettingsStatus(statusLabel, message: "已保存", isError: false)
            Log.shared.event(.info, .config, "settings_saved", fields: [("file", "debug.toml")])
        } catch {
            showSettingsStatus(statusLabel, message: "写入失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func refreshEvents() {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let lines = Log.shared.recentEvents().map { event in
            "\(formatter.string(from: event.time)) [\(event.category)] \(event.level.label) \(event.message)"
        }
        let text = lines.joined(separator: "\n")
        if eventsTextView.string != text {
            eventsTextView.string = text
            if !text.isEmpty {
                eventsTextView.scrollToEndOfDocument(nil)
            }
        }
    }

    private func refreshPermissions() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        micLabel.stringValue = "麦克风：\(permissionDescription(mic))"
        let monitor = CGPreflightListenEventAccess()
        monitorLabel.stringValue = monitor ? "输入监控：已授权" : "输入监控：未授权（点右侧按钮请求）"
    }

    private func requestMicrophone() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                Task { @MainActor in self.refreshPermissions() }
            }
        default:
            if let url = URL(string: SystemSettingsLinks.microphone) {
                NSWorkspace.shared.open(url)
            }
        }
        refreshPermissions()
    }

    private func requestInputMonitoring() {
        if !CGPreflightListenEventAccess() {
            NSApp.activate(ignoringOtherApps: true)
            _ = CGRequestListenEventAccess()
        }
        refreshPermissions()
        AppRuntime.shared.refreshHoldMonitorIfActive()
        guard !CGPreflightListenEventAccess() else {
            showSettingsStatus(statusLabel, message: "输入监控已授权，长按检测已启用", isError: false)
            return
        }
        // The TCC alert only appears once per install; after a denial (or for a dev build
        // that the pane has not listed yet) the request API returns silently. Open the exact
        // pane so the user can switch Microtype on, or add it with "+" if it is missing.
        showSettingsStatus(
            statusLabel,
            message: "请在「输入监控」里打开 Microtype；列表没有就点 + 添加 ~/Library/Input Methods/Microtype.app",
            isError: true
        )
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if !CGPreflightListenEventAccess() {
                openInputMonitoringSettings()
            }
        }
    }

    private func openInputMonitoringSettings() {
        if let url = URL(string: SystemSettingsLinks.inputMonitoring) {
            NSWorkspace.shared.open(url)
        }
    }

    private func openLogDirectory() {
        let dir = AppPaths.logDir(override: logDirField.stringValue)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    private func copyDiagnostics() {
        let snapshot = SettingsIO.loadSnapshot()
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        var lines: [String] = []
        lines.append("Microtype \(AppInfo.version) macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("config_dir=\(AppPaths.configDir().path)")
        lines.append("microphone=\(permissionDescription(mic))")
        lines.append("input_monitoring=\(CGPreflightListenEventAccess() ? "granted" : "missing")")
        lines.append("llm_enabled=\(snapshot.llm.enabled) llm_mode=\(snapshot.llm.mode.rawValue) asr_configured=\(snapshot.asr.isConfigured()) llm_configured=\(snapshot.llm.isConfigured())")
        lines.append("config_errors=\(snapshot.errors.count) warnings=\(snapshot.warnings.count)")
        for issue in snapshot.issues.prefix(10) {
            lines.append("issue: \(issue)")
        }
        lines.append("recent_events:")
        lines += Log.shared.recentEvents().map { "[\($0.category)] \($0.level.label) \($0.message)" }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        showSettingsStatus(statusLabel, message: "诊断信息已复制到剪贴板", isError: false)
    }
}
