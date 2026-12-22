import Foundation

@main
struct TestMain {
    @MainActor
    static func main() async {
        let filter = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : nil
        var passed = 0
        var failed = 0
        var skipped = 0
        for test in allTests() {
            if let filter, !test.name.contains(filter) { continue }
            let run = TestRun(name: test.name)
            currentTestRun = run
            do {
                try await test.body()
            } catch let skip as TestSkip {
                skipped += 1
                print("SKIP \(test.name): \(skip.reason)")
                currentTestRun = nil
                continue
            } catch {
                run.failures.append("unexpected error: \(error)")
            }
            currentTestRun = nil
            if run.failures.isEmpty {
                passed += 1
                print("PASS \(test.name)")
            } else {
                failed += 1
                print("FAIL \(test.name)")
                for failure in run.failures {
                    print("   - \(failure)")
                }
            }
        }
        print("tests: \(passed) passed, \(failed) failed, \(skipped) skipped")
        exit(failed == 0 ? 0 : 1)
    }
}
