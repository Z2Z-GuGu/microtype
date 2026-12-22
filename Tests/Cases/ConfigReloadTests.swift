import Foundation

func makeTempDir(_ label: String = "config") -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("microtype-\(label)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func writeFile(_ url: URL, _ text: String) {
    try? text.write(to: url, atomically: true, encoding: .utf8)
}

enum ConfigReloadTests {
    static var all: [TestCase] {
        [
            TestCase("ConfigReload.badConfigKeepsOldValueAndLogsLine") {
                let dir = makeTempDir()
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaults = AppPaths.defaultsDir()
                ConfigStore.generateDefaultsIfNeeded(configDir: dir, defaultsDir: defaults)
                let generalURL = dir.appendingPathComponent("general.toml")
                writeFile(generalURL, "hold_ms = 300\n")
                let manager = ConfigManager(configDir: dir, defaultsDir: defaults, debounce: 0.05, generateDefaults: false, watch: false)
                expectEqual(manager.snapshot.general.holdMs, 300)

                let logURL = dir.appendingPathComponent("events.log")
                Log.shared.setMirror(logURL)
                Log.shared.setRunId("reload-test")
                defer { Log.shared.setMirror(nil); Log.shared.setRunId(nil) }

                writeFile(generalURL, "hold_ms = 300\nbroken = [\n")
                manager.reloadNow()
                expectEqual(manager.snapshot.general.holdMs, 300, "old good value must remain active")
                let error = manager.snapshot.errors.first { $0.file == "general.toml" }
                expectNotNil(error, "parse error should be exposed")
                expectNotNil(error?.line, "issue should carry line number")
                let logged = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
                expect(logged.contains("event=config_reload_failed"), "failure must be logged")
                expect(logged.contains("file=general.toml"), "log should name file")
                expect(logged.contains("line=2"), "log should include line number")
                expect(logged.contains("run=reload-test"), "log should include run id")
            },
            TestCase("ConfigReload.fixedConfigReplacesValue") {
                let dir = makeTempDir()
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaults = AppPaths.defaultsDir()
                ConfigStore.generateDefaultsIfNeeded(configDir: dir, defaultsDir: defaults)
                let generalURL = dir.appendingPathComponent("general.toml")
                writeFile(generalURL, "hold_ms = 300\n")
                let manager = ConfigManager(configDir: dir, defaultsDir: defaults, generateDefaults: false)
                writeFile(generalURL, "hold_ms = [\n")
                manager.reloadNow()
                expectEqual(manager.snapshot.general.holdMs, 300)
                writeFile(generalURL, "hold_ms = 450\nduck_ratio = 0.35\n")
                manager.reloadNow()
                expectEqual(manager.snapshot.general.holdMs, 450)
                expectClose(manager.snapshot.general.duckRatio, 0.35, tolerance: 0.0001)
                expect(manager.snapshot.errors.isEmpty, "errors cleared after fix: \(manager.snapshot.errors)")
            },
            TestCase("ConfigReload.unknownFieldWarnsButAppliesValidFields") {
                let dir = makeTempDir()
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaults = AppPaths.defaultsDir()
                ConfigStore.generateDefaultsIfNeeded(configDir: dir, defaultsDir: defaults)
                let manager = ConfigManager(configDir: dir, defaultsDir: defaults, generateDefaults: false)
                writeFile(dir.appendingPathComponent("general.toml"), "hold_ms = 280\ntypo_field = true\n")
                manager.reloadNow()
                expectEqual(manager.snapshot.general.holdMs, 280)
                expect(manager.snapshot.warnings.contains { $0.key == "typo_field" })
                expect(manager.snapshot.errors.isEmpty)
            },
            TestCase("ConfigReload.onChangeCalledWithSnapshot") {
                let dir = makeTempDir()
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaults = AppPaths.defaultsDir()
                ConfigStore.generateDefaultsIfNeeded(configDir: dir, defaultsDir: defaults)
                let manager = ConfigManager(configDir: dir, defaultsDir: defaults, generateDefaults: false)
                var received: [ConfigSnapshot] = []
                manager.onChange = { received.append($0) }
                writeFile(dir.appendingPathComponent("general.toml"), "hold_ms = 410\n")
                manager.reloadNow()
                expectEqual(received.count, 1)
                expectEqual(received.last?.general.holdMs, 410)
            },
            TestCase("ConfigReload.watcherDebouncesAndReloads") {
                let dir = makeTempDir()
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaults = AppPaths.defaultsDir()
                ConfigStore.generateDefaultsIfNeeded(configDir: dir, defaultsDir: defaults)
                let generalURL = dir.appendingPathComponent("general.toml")
                let manager = ConfigManager(configDir: dir, defaultsDir: defaults, debounce: 0.12, generateDefaults: false, watch: false)
                expectEqual(manager.snapshot.general.holdMs, 250)
                manager.startWatching()
                expect(manager.isWatching, "directory watcher should start")
                defer { manager.stopWatching() }

                // Several rapid writes must collapse into one debounced reload with the last value.
                writeFile(generalURL, "hold_ms = 311\n")
                writeFile(generalURL, "hold_ms = 322\n")
                writeFile(generalURL, "hold_ms = 333\n")
                try? await Task.sleep(nanoseconds: 700_000_000)
                expectEqual(manager.snapshot.general.holdMs, 333)

                // Bad write via watcher: old value remains, error surfaced.
                writeFile(generalURL, "hold_ms = 444\nbroken = [\n")
                try? await Task.sleep(nanoseconds: 700_000_000)
                expectEqual(manager.snapshot.general.holdMs, 333, "bad hot-reload keeps last good value")
                expectNotNil(manager.snapshot.errors.first { $0.file == "general.toml" })

                writeFile(generalURL, "hold_ms = 555\n")
                try? await Task.sleep(nanoseconds: 700_000_000)
                expectEqual(manager.snapshot.general.holdMs, 555)
                expect(manager.snapshot.errors.isEmpty)
            },
            TestCase("ConfigReload.deletedFileFallsBackToDefaults") {
                let dir = makeTempDir()
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaults = AppPaths.defaultsDir()
                ConfigStore.generateDefaultsIfNeeded(configDir: dir, defaultsDir: defaults)
                let generalURL = dir.appendingPathComponent("general.toml")
                writeFile(generalURL, "hold_ms = 333\n")
                let manager = ConfigManager(configDir: dir, defaultsDir: defaults, generateDefaults: false)
                expectEqual(manager.snapshot.general.holdMs, 333)
                try? FileManager.default.removeItem(at: generalURL)
                manager.reloadNow()
                expectEqual(manager.snapshot.general.holdMs, 250)
            },
            TestCase("ConfigReload.otherFilesUnaffectedByOneBadFile") {
                let dir = makeTempDir()
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaults = AppPaths.defaultsDir()
                ConfigStore.generateDefaultsIfNeeded(configDir: dir, defaultsDir: defaults)
                let manager = ConfigManager(configDir: dir, defaultsDir: defaults, generateDefaults: false)
                writeFile(dir.appendingPathComponent("asr.toml"), "model = \"groq-whisper\"\n")
                writeFile(dir.appendingPathComponent("llm.toml"), "broken = [\n")
                manager.reloadNow()
                expectEqual(manager.snapshot.asr.model, "groq-whisper")
                expectEqual(manager.snapshot.llm.model, "deepseek-chat", "bad llm keeps previous/default")
                expectNotNil(manager.snapshot.errors.first { $0.file == "llm.toml" })
            },
        ]
    }
}
