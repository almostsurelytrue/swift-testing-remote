import Testing
import UITesting

// Runs in the unit-test bundle (hosted in DemoApp), where launching an app
// through XCUI crashes the host, so `.launchesApp` throws instead.
struct UITestingEnvironmentTests {

    @Test
    func `a unit test bundle isn't a UI test runner`() {
        #expect(!UIAutomationEnvironment.isUITestRunner)
    }
}
