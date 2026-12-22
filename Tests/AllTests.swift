import Foundation

@MainActor
func allTests() -> [TestCase] {
    var tests: [TestCase] = []
    tests += HandlePolicyTests.all
    tests += StateMachineTests.all
    return tests
}
