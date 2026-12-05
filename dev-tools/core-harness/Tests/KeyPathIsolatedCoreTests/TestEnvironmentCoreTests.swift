import KeyPathCore
import Testing

@Suite("TestEnvironment Isolated Core Tests")
struct TestEnvironmentCoreTests {
    @Test("Detects SwiftPM test execution")
    func detectsSwiftPMTestExecution() {
        #expect(TestEnvironment.isRunningTests)
    }
}
