import Foundation
import os

/// Five boundary signposts: trigger release, ASR first char, ASR done, LLM first token, commit.
struct Signposts: Sendable {
    static let shared = Signposts()
    private let poster = OSSignposter(subsystem: AppInfo.subsystem, category: "signpost")

    func begin(_ name: StaticString) -> OSSignpostIntervalState {
        poster.beginInterval(name)
    }

    func end(_ name: StaticString, _ state: OSSignpostIntervalState) {
        poster.endInterval(name, state)
    }

    func event(_ name: StaticString) {
        poster.emitEvent(name)
    }

    func mark(_ name: StaticString) {
        poster.emitEvent(name)
    }
}
