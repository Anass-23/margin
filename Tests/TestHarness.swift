import Foundation
import Synchronization

struct SuiteSummary: Sendable {
    let name: String
    let passed: Int
    let failed: Int
    let assertions: Int
    let durationSeconds: Double

    var total: Int { passed + failed }
    var succeeded: Bool { failed == 0 }
}

struct TestCase: Sendable {
    let name: String
    let body: @Sendable () async throws -> Void
}

struct TestSuite: Sendable {
    let name: String
    private(set) var cases: [TestCase] = []

    init(name: String) {
        self.name = name
    }

    mutating func test(_ name: String, _ body: @escaping @Sendable () async throws -> Void) {
        cases.append(TestCase(name: name, body: body))
    }
}

final class TestCaseRecorder: Sendable {
    struct State: Sendable {
        var assertions: Int = 0
        var failures: [String] = []
    }

    @TaskLocal static var current: TestCaseRecorder?

    /// Fallback slot for assertions invoked from non-Task threads (e.g. DispatchQueue stress tests).
    static let activeFallback = Mutex<TestCaseRecorder?>(nil)

    private let state = Mutex(State())

    func recordPass() {
        state.withLock { $0.assertions += 1 }
    }

    func recordFailure(_ description: String) {
        state.withLock {
            $0.assertions += 1
            $0.failures.append(description)
        }
    }

    func snapshot() -> State {
        state.withLock { $0 }
    }

    static var active: TestCaseRecorder? {
        if let taskBound = current {
            return taskBound
        }
        return activeFallback.withLock { $0 }
    }
}

private func recordAssertion(
    passed: Bool,
    failureMessage: @autoclosure () -> String,
    file: StaticString,
    line: UInt
) {
    let location = "\(file):\(line)"
    if let recorder = TestCaseRecorder.active {
        if passed {
            recorder.recordPass()
        } else {
            recorder.recordFailure("\(location) — \(failureMessage())")
        }
    } else if !passed {
        FileHandle.standardError.write(Data("Assertion failed outside suite at \(location): \(failureMessage())\n".utf8))
    }
}

func expect(
    _ condition: @autoclosure () -> Bool,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #fileID,
    line: UInt = #line
) {
    let ok = condition()
    recordAssertion(
        passed: ok,
        failureMessage: {
            let custom = message()
            return custom.isEmpty ? "Expected condition to be true" : custom
        }(),
        file: file,
        line: line
    )
}

func expectEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #fileID,
    line: UInt = #line
) {
    let ok = (actual == expected)
    recordAssertion(
        passed: ok,
        failureMessage: {
            let custom = message()
            let detail = "Expected \(String(reflecting: expected)), got \(String(reflecting: actual))"
            return custom.isEmpty ? detail : "\(custom) (\(detail))"
        }(),
        file: file,
        line: line
    )
}

func expectNotEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #fileID,
    line: UInt = #line
) {
    let ok = (actual != expected)
    recordAssertion(
        passed: ok,
        failureMessage: {
            let custom = message()
            let detail = "Expected value not equal to \(String(reflecting: expected))"
            return custom.isEmpty ? detail : "\(custom) (\(detail))"
        }(),
        file: file,
        line: line
    )
}

func expectClose(
    _ actual: Double,
    _ expected: Double,
    accuracy: Double = 1e-6,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #fileID,
    line: UInt = #line
) {
    let delta = abs(actual - expected)
    let ok = delta <= accuracy && !actual.isNaN && !expected.isNaN
    recordAssertion(
        passed: ok,
        failureMessage: {
            let custom = message()
            let detail = "Expected \(expected) ± \(accuracy), got \(actual) (|Δ| = \(delta))"
            return custom.isEmpty ? detail : "\(custom) (\(detail))"
        }(),
        file: file,
        line: line
    )
}

@discardableResult
func expectThrows<T>(
    _ message: @autoclosure () -> String = "",
    file: StaticString = #fileID,
    line: UInt = #line,
    _ operation: () async throws -> T
) async -> (any Error)? {
    let customMessage = message()
    do {
        _ = try await operation()
        recordAssertion(
            passed: false,
            failureMessage: customMessage.isEmpty ? "Expected expression to throw an error, but it succeeded" : customMessage,
            file: file,
            line: line
        )
        return nil
    } catch {
        recordAssertion(
            passed: true,
            failureMessage: "",
            file: file,
            line: line
        )
        return error
    }
}

@discardableResult
func expectThrows<T, E: Error & Equatable>(
    of expectedError: E,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #fileID,
    line: UInt = #line,
    _ operation: () async throws -> T
) async -> E? {
    let customMessage = message()
    do {
        _ = try await operation()
        recordAssertion(
            passed: false,
            failureMessage: customMessage.isEmpty
                ? "Expected error \(String(reflecting: expectedError)), but operation succeeded"
                : customMessage,
            file: file,
            line: line
        )
        return nil
    } catch let matched as E {
        let ok = (matched == expectedError)
        recordAssertion(
            passed: ok,
            failureMessage: {
                let detail = "Expected error \(String(reflecting: expectedError)), got \(String(reflecting: matched))"
                return customMessage.isEmpty ? detail : "\(customMessage) (\(detail))"
            }(),
            file: file,
            line: line
        )
        return matched
    } catch {
        recordAssertion(
            passed: false,
            failureMessage: {
                let detail = "Expected error of type \(E.self) (\(String(reflecting: expectedError))), got \(String(reflecting: error))"
                return customMessage.isEmpty ? detail : "\(customMessage) (\(detail))"
            }(),
            file: file,
            line: line
        )
        return nil
    }
}

@discardableResult
func runSuite(
    _ name: String,
    _ configure: (inout TestSuite) -> Void
) async -> SuiteSummary {
    var suite = TestSuite(name: name)
    configure(&suite)
    return await executeSuite(suite)
}

@discardableResult
func runSuite(
    _ name: String,
    tests: [(String, @Sendable () async throws -> Void)]
) async -> SuiteSummary {
    var suite = TestSuite(name: name)
    for (testName, body) in tests {
        suite.test(testName, body)
    }
    return await executeSuite(suite)
}

private func executeSuite(_ suite: TestSuite) async -> SuiteSummary {
    let clock = ContinuousClock()
    let started = clock.now
    var passed = 0
    var failed = 0
    var totalAssertions = 0

    for testCase in suite.cases {
        let recorder = TestCaseRecorder()
        TestCaseRecorder.activeFallback.withLock { $0 = recorder }
        await TestCaseRecorder.$current.withValue(recorder) {
            do {
                try await testCase.body()
            } catch {
                recorder.recordFailure("Uncaught error: \(String(reflecting: error))")
            }
        }
        TestCaseRecorder.activeFallback.withLock { $0 = nil }

        let result = recorder.snapshot()
        totalAssertions += result.assertions
        if result.failures.isEmpty {
            passed += 1
            print("  PASS  \(suite.name) :: \(testCase.name)")
        } else {
            failed += 1
            print("  FAIL  \(suite.name) :: \(testCase.name)")
            for failure in result.failures {
                print("        \(failure)")
            }
        }
    }

    let elapsed = started.duration(to: clock.now)
    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
    let ms = String(format: "%.1f", seconds * 1000)

    if failed == 0 {
        print("Suite '\(suite.name)': \(passed)/\(suite.cases.count) passed (\(totalAssertions) assertions, \(ms) ms)\n")
    } else {
        print("Suite '\(suite.name)': \(passed)/\(suite.cases.count) passed, \(failed) FAILED (\(totalAssertions) assertions, \(ms) ms)\n")
    }

    return SuiteSummary(
        name: suite.name,
        passed: passed,
        failed: failed,
        assertions: totalAssertions,
        durationSeconds: seconds
    )
}

func finishTestRun(_ summaries: [SuiteSummary]) -> Never {
    let totalPassed = summaries.reduce(0) { $0 + $1.passed }
    let totalFailed = summaries.reduce(0) { $0 + $1.failed }
    let totalAssertions = summaries.reduce(0) { $0 + $1.assertions }
    let totalDurationMs = summaries.reduce(0.0) { $0 + $1.durationSeconds } * 1000

    let status = totalFailed == 0 ? "PASSED" : "FAILED"
    print(String(
        format: "=== %@: %d suites, %d passed, %d failed (%d assertions, %.1f ms) ===",
        status,
        summaries.count,
        totalPassed,
        totalFailed,
        totalAssertions,
        totalDurationMs
    ))
    fflush(stdout)
    fflush(stderr)
    Foundation.exit(totalFailed == 0 ? EXIT_SUCCESS : EXIT_FAILURE)
}
