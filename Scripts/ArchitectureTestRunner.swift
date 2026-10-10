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
        suite.run()
        guard let result = suite.testRun else { fatalError("No architecture test results") }
        print("Isolated architecture tests: \(result.executionCount) executed, \(result.totalFailureCount) failures")
        exit(result.totalFailureCount == 0 && result.executionCount == 126 ? 0 : 1)
    }
}
