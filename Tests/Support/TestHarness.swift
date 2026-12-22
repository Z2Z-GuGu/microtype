import Foundation

/// Handled by tests directly instead of throwing out of the whole suite.
struct TestSkip: Error {
    let reason: String
}

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

final class TestRun {
    let name: String
    var failures: [String] = []
    init(name: String) { self.name = name }
}

@MainActor var currentTestRun: TestRun?

@MainActor
func recordFailure(_ message: String, file: StaticString, line: UInt) {
    let entry = "\(message) (\(file):\(line))"
    if let run = currentTestRun {
        run.failures.append(entry)
    } else {
        print("ASSERT OUTSIDE TEST: \(entry)")
    }
}

@MainActor
func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", file: StaticString = #fileID, line: UInt = #line) {
    if !condition() {
        recordFailure(message.isEmpty ? "expectation failed" : message, file: file, line: line)
    }
}

@MainActor
func expectEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ message: String = "", file: StaticString = #fileID, line: UInt = #line) {
    if lhs != rhs {
        recordFailure("\(message.isEmpty ? "not equal" : message): lhs=\(lhs) rhs=\(rhs)", file: file, line: line)
    }
}

@MainActor
func expectNotEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ message: String = "", file: StaticString = #fileID, line: UInt = #line) {
    if lhs == rhs {
        recordFailure("\(message.isEmpty ? "unexpected equal" : message): \(lhs)", file: file, line: line)
    }
}

@MainActor
func expectNotNil<T>(_ value: T?, _ message: String = "", file: StaticString = #fileID, line: UInt = #line) {
    if value == nil {
        recordFailure(message.isEmpty ? "expected non-nil" : message, file: file, line: line)
    }
}

@MainActor
func expectNil<T>(_ value: T?, _ message: String = "", file: StaticString = #fileID, line: UInt = #line) {
    if let value {
        recordFailure("\(message.isEmpty ? "expected nil" : message): got \(value)", file: file, line: line)
    }
}

@MainActor
func expectClose(_ lhs: Double, _ rhs: Double, tolerance: Double, _ message: String = "", file: StaticString = #fileID, line: UInt = #line) {
    if abs(lhs - rhs) > tolerance {
        recordFailure("\(message.isEmpty ? "not close" : message): lhs=\(lhs) rhs=\(rhs) tolerance=\(tolerance)", file: file, line: line)
    }
}

@MainActor
func expectClose(_ lhs: Float, _ rhs: Float, tolerance: Float, _ message: String = "", file: StaticString = #fileID, line: UInt = #line) {
    if abs(lhs - rhs) > tolerance {
        recordFailure("\(message.isEmpty ? "not close" : message): lhs=\(lhs) rhs=\(rhs) tolerance=\(tolerance)", file: file, line: line)
    }
}

func skipTest(_ reason: String) throws -> Never {
    throw TestSkip(reason: reason)
}

struct TestCase {
    let name: String
    let body: @MainActor () async throws -> Void

    init(_ name: String, _ body: @escaping @MainActor () async throws -> Void) {
        self.name = name
        self.body = body
    }
}

struct TestSuite {
    static func caseNamed(_ name: String, _ body: @escaping @MainActor () async throws -> Void) -> TestCase {
        TestCase(name, body)
    }
}
