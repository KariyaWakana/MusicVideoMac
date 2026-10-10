import XCTest
import Darwin

// Run the exact XCTest cases without launching the application or its defaults.
@main
struct PersistenceTestRunner {
    static func main() {
        let suite = XCTestSuite(forTestCaseClass: SettingsPersistenceTests.self)
        suite.run()
        guard let result = suite.testRun else { fatalError("No persistence test results") }
        print("Isolated persistence tests: \(result.executionCount) executed, \(result.totalFailureCount) failures")
        exit(result.totalFailureCount == 0 && result.executionCount > 0 ? 0 : 1)
    }
}
