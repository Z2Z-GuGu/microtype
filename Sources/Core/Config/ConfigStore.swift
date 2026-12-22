import Foundation

/// First-run generation and small filesystem helpers for the config directory.
enum ConfigStore {
    /// Copies shipped defaults into `configDir` for files that do not exist yet.
    /// Existing files are never overwritten. New files get mode 0600.
    @discardableResult
    static func generateDefaultsIfNeeded(configDir: URL, defaultsDir: URL?) -> [String] {
        let fm = FileManager.default
        if !fm.fileExists(atPath: configDir.path) {
            do {
                try fm.createDirectory(at: configDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch {
                Log.shared.event(.error, .config, "config_dir_create_failed", fields: [
                    ("dir", configDir.path), ("error", error.localizedDescription),
                ])
                return []
            }
        }
        guard let defaultsDir else { return [] }
        var created: [String] = []
        for file in ConfigFile.allCases {
            let destination = configDir.appendingPathComponent(file.rawValue)
            if fm.fileExists(atPath: destination.path) { continue }
            let source = defaultsDir.appendingPathComponent(file.rawValue)
            guard fm.fileExists(atPath: source.path) else { continue }
            do {
                try fm.copyItem(at: source, to: destination)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                created.append(file.rawValue)
            } catch {
                Log.shared.event(.error, .config, "config_default_copy_failed", fields: [
                    ("file", file.rawValue), ("error", error.localizedDescription),
                ])
            }
        }
        return created
    }

    static func readText(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func filePermissions(_ url: URL) -> Int? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mode = attrs[.posixPermissions] as? NSNumber else { return nil }
        return mode.intValue
    }
}
