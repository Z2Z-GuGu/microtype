import Foundation

enum ConfigFirstRunTests {
    static var all: [TestCase] {
        [
            TestCase("ConfigFirstRun.createsMissingFilesWith0600") {
                let dir = makeTempDir("firstrun")
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaultsDir = AppPaths.defaultsDir()
                expectNotNil(defaultsDir, "defaults dir required")
                let nested = dir.appendingPathComponent("Microtype", isDirectory: true)
                let created = ConfigStore.generateDefaultsIfNeeded(configDir: nested, defaultsDir: defaultsDir)
                expectEqual(created.sorted(), ConfigFile.allCases.map { $0.rawValue }.sorted())
                for file in ConfigFile.allCases {
                    let url = nested.appendingPathComponent(file.rawValue)
                    let perms = ConfigStore.filePermissions(url)
                    expectEqual(perms, 0o600, "\(file.rawValue) permissions should be 0600")
                    let content = ConfigStore.readText(url)
                    let shipped = defaultsDir.map { ConfigStore.readText($0.appendingPathComponent(file.rawValue)) } ?? nil
                    expectEqual(content, shipped, "\(file.rawValue) content should match shipped default")
                }
                expectEqual(ConfigStore.filePermissions(nested), 0o700, "config dir should be 0700")
            },
            TestCase("ConfigFirstRun.secondRunDoesNotOverwriteUserFile") {
                let dir = makeTempDir("firstrun")
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaultsDir = AppPaths.defaultsDir()
                let first = ConfigStore.generateDefaultsIfNeeded(configDir: dir, defaultsDir: defaultsDir)
                expectEqual(first.count, 5)
                let generalURL = dir.appendingPathComponent("general.toml")
                writeFile(generalURL, "# user edit\nhold_ms = 999\n")
                let second = ConfigStore.generateDefaultsIfNeeded(configDir: dir, defaultsDir: defaultsDir)
                expect(second.isEmpty, "second run must not create/overwrite anything")
                expectEqual(ConfigStore.readText(generalURL), "# user edit\nhold_ms = 999\n")
                expectEqual(ConfigStore.filePermissions(generalURL), 0o600)
            },
            TestCase("ConfigFirstRun.onlyMissingFilesAreCopied") {
                let dir = makeTempDir("firstrun")
                defer { try? FileManager.default.removeItem(at: dir) }
                let defaultsDir = AppPaths.defaultsDir()
                let existingURL = dir.appendingPathComponent("asr.toml")
                writeFile(existingURL, "model = \"mine\"\n")
                try? FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: existingURL.path)
                let created = ConfigStore.generateDefaultsIfNeeded(configDir: dir, defaultsDir: defaultsDir)
                expectEqual(created.count, 4)
                expect(!created.contains("asr.toml"))
                expectEqual(ConfigStore.readText(existingURL), "model = \"mine\"\n")
                expectEqual(ConfigStore.filePermissions(existingURL), 0o640, "pre-existing file permissions untouched")
            },
            TestCase("ConfigFirstRun.missingDefaultsIsSafe") {
                let dir = makeTempDir("firstrun")
                defer { try? FileManager.default.removeItem(at: dir) }
                let created = ConfigStore.generateDefaultsIfNeeded(configDir: dir, defaultsDir: nil)
                expect(created.isEmpty)
            },
            TestCase("ConfigFirstRun.managerGeneratesAndLoadsDefaults") {
                let dir = makeTempDir("firstrun")
                defer { try? FileManager.default.removeItem(at: dir) }
                let manager = ConfigManager(configDir: dir, defaultsDir: AppPaths.defaultsDir(), generateDefaults: true)
                for file in ConfigFile.allCases {
                    expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(file.rawValue).path), "\(file.rawValue) exists")
                }
                expectEqual(manager.snapshot.general.holdMs, 250)
                expectEqual(manager.snapshot.asr.model, "whisper-1")
                expectEqual(manager.snapshot.llm.style, "natural")
                expectEqual(manager.snapshot.replacements.rules.count, 2)
                expect(manager.snapshot.errors.isEmpty, "no errors in generated defaults: \(manager.snapshot.errors)")
            },
        ]
    }
}
