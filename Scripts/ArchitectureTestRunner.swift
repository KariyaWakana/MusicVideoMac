import XCTest
import Darwin

@main
struct ArchitectureTestRunner {
    static func main() {
        let suite = XCTestSuite(name: "Isolated architecture tests")
        suite.addTest(XCTestSuite(forTestCaseClass: SettingsPersistenceTests.self))
        suite.addTest(XCTestSuite(forTestCaseClass: AlbumSessionTests.self))
        suite.addTest(XCTestSuite(forTestCaseClass: AlbumTransitionTests.self))
        suite.addTest(XCTestSuite(forTestCaseClass: VideoExportTests.self))
        suite.addTest(XCTestSuite(forTestCaseClass: AudioImportTests.self))
        suite.addTest(XCTestSuite(forTestCaseClass: RenderConfigurationTests.self))
        suite.addTest(XCTestSuite(forTestCaseClass: EditingBehaviorTests.self))
        let expectedCount = suite.testCaseCount
        guard expectedCount > 0, suite.tests.allSatisfy({ $0.testCaseCount > 0 }) else {
            fatalError("An architecture test suite is empty")
        }
        suite.run()
        guard let result = suite.testRun else { fatalError("No architecture test results") }
        print("Isolated architecture tests: \(result.executionCount) executed, \(result.totalFailureCount) failures")
        exit(result.totalFailureCount == 0 && result.executionCount == expectedCount ? 0 : 1)
    }
}
