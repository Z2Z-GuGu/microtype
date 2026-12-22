import Foundation

@MainActor
func allTests() -> [TestCase] {
    var tests: [TestCase] = []
    tests += HandlePolicyTests.all
    return tests
}
