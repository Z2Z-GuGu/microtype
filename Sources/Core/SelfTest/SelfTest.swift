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
    default:
        print("selftest \(subcommand): not implemented yet")
        return 1
    }
}

func defaultFileText(_ file: ConfigFile) -> String? {
    guard let dir = AppPaths.defaultsDir() else { return nil }
    return ConfigStore.readText(dir.appendingPathComponent(file.rawValue))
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
