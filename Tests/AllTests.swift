import Foundation

@MainActor
func allTests() -> [TestCase] {
    var tests: [TestCase] = []
    tests += HandlePolicyTests.all
    tests += StateMachineTests.all
    tests += SettingsKeyTests.all
    tests += PanelLayoutTests.all
    tests += ConfigParseTests.all
    return tests
}
