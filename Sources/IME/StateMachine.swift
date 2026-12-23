import Foundation

enum StateEvent: Equatable, Sendable {
    case triggerPressed
    case release
    case asrFinal(polish: Bool)
    case asrEmpty
    case asrFailed
    case llmFinished
    case commit
    case cancel
    case retry
}

enum TransitionError: Error, Equatable, CustomStringConvertible {
    case invalid(from: IMEState, event: StateEvent)

    var description: String {
        switch self {
        case .invalid(let from, let event):
            return "invalid transition \(from.rawValue) --\(event)-->"
        }
    }
}

/// Pure state machine. The state only changes when the transition is legal.
struct StateMachine: Equatable, Sendable {
    private(set) var state: IMEState

    init(initial: IMEState = .idle) {
        self.state = initial
    }

    @discardableResult
    mutating func transition(_ event: StateEvent) -> Result<IMEState, TransitionError> {
        // Cancel (Esc / deactivate) is always legal and returns to idle.
        if event == .cancel {
            state = .idle
            return .success(state)
        }

        let next: IMEState
        switch (state, event) {
        case (.idle, .triggerPressed):
            next = .recording

        case (.recording, .release):
            next = .transcribing

        case (.transcribing, .triggerPressed), (.polishing, .triggerPressed):
            next = .recording

        case (.transcribing, .asrFinal(let polish)):
            next = polish ? .polishing : .ready

        case (.transcribing, .asrEmpty), (.transcribing, .asrFailed):
            next = .failed

        case (.polishing, .llmFinished):
            next = .ready

        case (.ready, .commit), (.ready, .triggerPressed):
            next = event == .triggerPressed ? .recording : .idle

        case (.failed, .retry):
            next = .transcribing

        case (.failed, .triggerPressed):
            next = .recording

        default:
            return .failure(.invalid(from: state, event: event))
        }
        state = next
        return .success(next)
    }
}
