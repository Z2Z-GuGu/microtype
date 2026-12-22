import Foundation

/// Watches a directory for changes (atomic saves rename files, so watching the directory is more
/// reliable than watching individual files).
final class DirectoryWatcher: @unchecked Sendable {
    private let source: DispatchSourceFileSystemObject
    private let queue = DispatchQueue(label: "com.microtype.config.watch")

    init?(directory: URL, onChange: @escaping @Sendable () -> Void) {
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib, .extend, .link],
            queue: queue
        )
        source.setEventHandler(handler: onChange)
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    func cancel() {
        source.cancel()
    }

    deinit {
        source.cancel()
    }
}

/// Loads the five TOML files, reports issues, keeps old values when a file fails to parse and
/// hot-reloads on change (300 ms debounce) while preserving file order/comments (read-only here).
@MainActor
final class ConfigManager {
    let configDir: URL
    let defaultsDir: URL?
    let debounce: TimeInterval

    private(set) var snapshot = ConfigSnapshot()
    private(set) var rawTexts: [ConfigFile: String] = [:]
    private var issuesByFile: [ConfigFile: [ConfigIssue]] = [:]
    private var watcher: DirectoryWatcher?
    private var pendingReload: Task<Void, Never>?
    private(set) var isWatching = false
    var onChange: ((ConfigSnapshot) -> Void)?

    init(
        configDir: URL = AppPaths.configDir(),
        defaultsDir: URL? = AppPaths.defaultsDir(),
        debounce: TimeInterval = 0.3,
        generateDefaults: Bool = true,
        watch: Bool = false
    ) {
        self.configDir = configDir
        self.defaultsDir = defaultsDir
        self.debounce = debounce
        if generateDefaults {
            ConfigStore.generateDefaultsIfNeeded(configDir: configDir, defaultsDir: defaultsDir)
        }
        loadAll()
        if watch { startWatching() }
    }

    // MARK: Loading

    private func parse(file: ConfigFile, text: String) -> (value: Any?, issues: [ConfigIssue]) {
        switch file {
        case .general:
            let r = ConfigCodec.parseGeneral(text)
            return (r.value, r.issues)
        case .asr:
            let r = ConfigCodec.parseAsr(text)
            return (r.value, r.issues)
        case .llm:
            let r = ConfigCodec.parseLlm(text)
            return (r.value, r.issues)
        case .replacements:
            let r = ConfigCodec.parseReplacements(text)
            return (r.value, r.issues)
        case .debug:
            let r = ConfigCodec.parseDebug(text)
            return (r.value, r.issues)
        }
    }

    private func loadAll() {
        for file in ConfigFile.allCases {
            let url = configDir.appendingPathComponent(file.rawValue)
            guard let text = ConfigStore.readText(url) else {
                issuesByFile[file] = []
                continue
            }
            let parsed = parse(file: file, text: text)
            if let value = parsed.value {
                assign(value, to: file)
                rawTexts[file] = text
                issuesByFile[file] = parsed.issues
            } else {
                issuesByFile[file] = parsed.issues
            }
        }
        rebuildIssues()
        logIssues(snapshot.errors, event: "config_error")
        logIssues(snapshot.warnings, event: "config_warning")
        Log.shared.event(.info, .config, "config_loaded", fields: [
            ("dir", configDir.path),
            ("errors", String(snapshot.errors.count)),
            ("warnings", String(snapshot.warnings.count)),
        ])
        applyLogging()
    }

    private func assign(_ value: Any, to file: ConfigFile) {
        switch file {
        case .general: if let v = value as? GeneralConfig { snapshot.general = v }
        case .asr: if let v = value as? AsrConfig { snapshot.asr = v }
        case .llm: if let v = value as? LlmConfig { snapshot.llm = v }
        case .replacements: if let v = value as? ReplacementsConfig { snapshot.replacements = v }
        case .debug: if let v = value as? DebugConfig { snapshot.debug = v }
        }
    }

    private func rebuildIssues() {
        var issues: [ConfigIssue] = []
        for file in ConfigFile.allCases {
            issues += issuesByFile[file] ?? []
        }
        snapshot.issues = issues
    }

    private func logIssues(_ issues: [ConfigIssue], event: String) {
        for issue in issues {
            var fields: [(String, String)] = [("file", issue.file), ("message", issue.message)]
            if let key = issue.key { fields.append(("key", key)) }
            if let line = issue.line { fields.append(("line", String(line))) }
            Log.shared.event(issue.severity == .error ? .error : .info, .config, event, fields: fields)
        }
    }

    private func applyLogging() {
        let debug = snapshot.debug
        if debug.enabled, let level = LogLevel(name: debug.level) {
            Log.shared.setLevel(level)
        } else {
            Log.shared.setLevel(.info)
        }
        Log.shared.setHTTPDump(debug.dumpHttp)
    }

    // MARK: Reload

    /// Synchronously re-reads every file. Files that fail to parse keep their previous value.
    func reloadNow() {
        var reloadedCount = 0
        for file in ConfigFile.allCases {
            let url = configDir.appendingPathComponent(file.rawValue)
            guard let text = ConfigStore.readText(url) else {
                // Deleted or unreadable file: fall back to defaults.
                issuesByFile[file] = []
                rawTexts[file] = nil
                assign(defaultValue(for: file), to: file)
                reloadedCount += 1
                continue
            }
            let parsed = parse(file: file, text: text)
            guard let value = parsed.value else {
                // Keep previous good value; expose the parse error (with line number) instead.
                issuesByFile[file] = parsed.issues
                for issue in parsed.issues {
                    Log.shared.event(.error, .config, "config_reload_failed", fields: [
                        ("file", issue.file),
                        ("line", issue.line.map(String.init) ?? "?"),
                        ("message", issue.message),
                    ])
                }
                continue
            }
            assign(value, to: file)
            rawTexts[file] = text
            issuesByFile[file] = parsed.issues
            reloadedCount += 1
            for issue in parsed.issues {
                let level: LogLevel = issue.severity == .error ? .error : .info
                let event = issue.severity == .error ? "config_error" : "config_warning"
                var fields: [(String, String)] = [("file", issue.file), ("message", issue.message)]
                if let key = issue.key { fields.append(("key", key)) }
                if let line = issue.line { fields.append(("line", String(line))) }
                Log.shared.event(level, .config, event, fields: fields)
            }
        }
        rebuildIssues()
        applyLogging()
        Log.shared.event(.info, .config, "config_reloaded", fields: [
            ("files", String(reloadedCount)),
            ("errors", String(snapshot.errors.count)),
        ])
        onChange?(snapshot)
    }

    private func defaultValue(for file: ConfigFile) -> Any {
        switch file {
        case .general: return GeneralConfig()
        case .asr: return AsrConfig()
        case .llm: return LlmConfig()
        case .replacements: return ReplacementsConfig()
        case .debug: return DebugConfig()
        }
    }

    /// Debounced reload triggered by filesystem events.
    func scheduleReload() {
        pendingReload?.cancel()
        let delay = debounce
        pendingReload = Task { @MainActor [weak self] in
            let nanoseconds = UInt64(max(0, delay) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.reloadNow()
        }
    }

    // MARK: Watching

    func startWatching() {
        guard !isWatching else { return }
        let dir = configDir
        watcher = DirectoryWatcher(directory: dir) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleReload()
            }
        }
        isWatching = watcher != nil
        if !isWatching {
            Log.shared.event(.warn, .config, "config_watch_failed", fields: [("dir", dir.path)])
        }
    }

    func stopWatching() {
        pendingReload?.cancel()
        pendingReload = nil
        watcher?.cancel()
        watcher = nil
        isWatching = false
    }
}
