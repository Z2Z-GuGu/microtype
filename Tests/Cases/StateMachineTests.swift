import Foundation

enum StateMachineTests {
    static func apply(_ sm: inout StateMachine, _ events: [StateEvent]) -> Result<IMEState, TransitionError> {
        var result: Result<IMEState, TransitionError> = .success(sm.state)
        for event in events {
            result = sm.transition(event)
            if case .failure = result { return result }
        }
        return result
    }

    static var all: [TestCase] {
        [
            TestCase("StateMachine.happyPathWithPolish") {
                var sm = StateMachine()
                let r = apply(&sm, [.triggerPressed, .release, .asrFinal(polish: true), .llmFinished, .commit])
                expectEqual(try? r.get(), .idle)
                expectEqual(sm.state, .idle)
            },
            TestCase("StateMachine.happyPathWithoutPolish") {
                var sm = StateMachine()
                let r = apply(&sm, [.triggerPressed, .release, .asrFinal(polish: false), .commit])
                expectEqual(try? r.get(), .idle)
            },
            TestCase("StateMachine.failureRetryAndDiscard") {
                var sm = StateMachine()
                expectEqual(try? apply(&sm, [.triggerPressed, .release, .asrFailed]).get(), .failed)
                expectEqual(try? sm.transition(.retry).get(), .transcribing)
                expectEqual(try? sm.transition(.asrFinal(polish: false)).get(), .ready)
                expectEqual(try? sm.transition(.commit).get(), .idle)

                var sm2 = StateMachine()
                _ = apply(&sm2, [.triggerPressed, .release, .asrFailed])
                expectEqual(try? sm2.transition(.retry).get(), .transcribing)
                expectEqual(try? sm2.transition(.asrEmpty).get(), .failed)
                expectEqual(try? sm2.transition(.cancel).get(), .idle)
            },
            TestCase("StateMachine.emptyResultGoesToFailed") {
                var sm = StateMachine()
                _ = apply(&sm, [.triggerPressed, .release])
                expectEqual(try? sm.transition(.asrEmpty).get(), .failed)
            },
            TestCase("StateMachine.readyAndFailedCanStartNewSegment") {
                var sm = StateMachine()
                _ = apply(&sm, [.triggerPressed, .release, .asrFinal(polish: false)])
                expectEqual(try? sm.transition(.triggerPressed).get(), .recording)

                var sm2 = StateMachine()
                _ = apply(&sm2, [.triggerPressed, .release, .asrFailed])
                expectEqual(try? sm2.transition(.triggerPressed).get(), .recording)

                var sm3 = StateMachine()
                _ = apply(&sm3, [.triggerPressed, .release])
                expectEqual(try? sm3.transition(.triggerPressed).get(), .recording, "transcribing can restart recording")

                var sm4 = StateMachine()
                _ = apply(&sm4, [.triggerPressed, .release, .asrFinal(polish: true)])
                expectEqual(try? sm4.transition(.triggerPressed).get(), .recording, "polishing can restart recording")
            },
            TestCase("StateMachine.escReturnsToIdleFromEveryState") {
                for state in [IMEState.idle, .recording, .transcribing, .polishing, .ready, .failed] {
                    var sm = StateMachine(initial: state)
                    expectEqual(try? sm.transition(.cancel).get(), .idle, "cancel from \(state)")
                    expectEqual(sm.state, .idle)
                }
            },
            TestCase("StateMachine.illegalTransitionsKeepState") {
                let cases: [(IMEState, StateEvent)] = [
                    (.idle, .release), (.idle, .asrFailed), (.idle, .asrFinal(polish: true)),
                    (.idle, .asrEmpty), (.idle, .llmFinished), (.idle, .commit), (.idle, .retry),
                    (.recording, .triggerPressed), (.recording, .asrFailed), (.recording, .asrFinal(polish: false)),
                    (.recording, .llmFinished), (.recording, .commit), (.recording, .retry),
                    (.transcribing, .release), (.transcribing, .llmFinished),
                    (.transcribing, .commit), (.transcribing, .retry),
                    (.polishing, .release), (.polishing, .asrFailed),
                    (.polishing, .commit), (.polishing, .retry), (.polishing, .asrFinal(polish: false)),
                    (.ready, .release), (.ready, .asrFailed), (.ready, .asrFinal(polish: false)),
                    (.ready, .llmFinished), (.ready, .retry), (.ready, .asrEmpty),
                    (.failed, .release), (.failed, .asrFailed), (.failed, .asrFinal(polish: true)),
                    (.failed, .llmFinished), (.failed, .commit),
                ]
                for (state, event) in cases {
                    var sm = StateMachine(initial: state)
                    let result = sm.transition(event)
                    if case .success = result {
                        expect(false, "expected \(state.rawValue) + \(event) to be illegal")
                    }
                    expectEqual(sm.state, state, "state must remain \(state.rawValue) after illegal \(event)")
                }
            },
        ]
    }
}
