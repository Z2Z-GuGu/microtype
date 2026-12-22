import Foundation

let version = "0.1.0"
let args = CommandLine.arguments
if args.count >= 2 && args[1] == "--version" {
    print("Microtype \(version)")
    exit(0)
}
print("Microtype \(version) skeleton")
