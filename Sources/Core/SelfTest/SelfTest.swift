import Foundation

/// Entry point for `--selftest <subcommand>`; never starts IMKServer.
func runSelfTest(subcommand: String) -> Int32 {
    switch subcommand {
    case "config":
        print("selftest config: not implemented yet")
        return 1
    default:
        print("selftest \(subcommand): not implemented yet")
        return 1
    }
}
