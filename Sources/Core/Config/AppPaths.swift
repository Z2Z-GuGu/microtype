import Foundation

enum AppPaths {
    static func configDir() -> URL {
        if let env = ProcessInfo.processInfo.environment["MICROTYPE_CONFIG_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Microtype", isDirectory: true)
    }

    static func logDir(override: String = "") -> URL {
        if let env = ProcessInfo.processInfo.environment["MICROTYPE_LOG_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        }
        if !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Microtype", isDirectory: true)
    }

    /// Directory containing the shipped default TOML files.
    static func defaultsDir() -> URL? {
        let env = ProcessInfo.processInfo.environment
        if let p = env["MICROTYPE_DEFAULTS_DIR"], !p.isEmpty {
            return URL(fileURLWithPath: p, isDirectory: true)
        }
        if let r = env["MICROTYPE_RESOURCES_DIR"], !r.isEmpty {
            let dir = URL(fileURLWithPath: r, isDirectory: true).appendingPathComponent("defaults", isDirectory: true)
            if FileManager.default.fileExists(atPath: dir.path) { return dir }
        }
        if let res = Bundle.main.resourceURL {
            let dir = res.appendingPathComponent("defaults", isDirectory: true)
            if FileManager.default.fileExists(atPath: dir.path) { return dir }
        }
        return nil
    }
}
