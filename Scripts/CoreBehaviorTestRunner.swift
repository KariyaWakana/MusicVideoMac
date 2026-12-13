import AppKit
import XCTest
import Darwin

@main
struct CoreBehaviorTestRunner {
    static func main() throws {
        // Hosting tests create off-screen windows, never activate the app or use
        // real album folders. Public-page tests remain explicit opt-in only.
        try registerTestFontIfProvided()
        _ = NSApplication.shared
        let suite = XCTestSuite(forTestCaseClass: CoreBehaviorTests.self)
        let expectedCount = suite.testCaseCount
        guard expectedCount > 0 else { fatalError("No core tests discovered") }
        suite.run()
        guard let result = suite.testRun else { fatalError("No core test results") }
        print("Core behavior tests: \(result.executionCount) executed, \(result.totalFailureCount) failures")
        exit(result.totalFailureCount == 0 && result.executionCount == expectedCount ? 0 : 1)
    }
}
