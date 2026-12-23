import Foundation

@MainActor
func allTests() -> [TestCase] {
    var tests: [TestCase] = []
    tests += HandlePolicyTests.all
    tests += StateMachineTests.all
    tests += SettingsKeyTests.all
    tests += PanelLayoutTests.all
    tests += ConfigParseTests.all
    tests += ConfigReloadTests.all
    tests += ConfigFirstRunTests.all
    tests += ResampleTests.all
    tests += SilenceGateTests.all
    tests += HoldStateTests.all
    tests += DuckRampTests.all
    tests += WavTests.all
    tests += AsrRequestTests.all
    tests += FinalFlowTests.all
    tests += RecordingLifecycleTests.all
    tests += PartialSchedulerTests.all
    tests += RetryTests.all
    tests += SseTests.all
    tests += PromptTests.all
    tests += PolishFlowTests.all
    tests += ReplacerTests.all
    tests += SettingsWritebackTests.all
    tests += HttpDumpTests.all
    tests += InfoPlistTests.all
    tests += InputDeviceMenuTests.all
    tests += StreamingPolishTests.all
    tests += RetainAndCaretTests.all
    tests += PanelRenderTests.all
    tests += SilenceGuardTests.all
    tests += AppPlumbingTests.all
    return tests
}
