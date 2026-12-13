import XCTest
@testable import mtsk

final class WebDAVBackgroundSyncOutcomeTests: XCTestCase {
    func testBackgroundTaskCompletionMapping() {
        XCTAssertTrue(MeViewModel.WebDAVAutoSyncOutcome.uploaded.backgroundTaskSucceeded)
        XCTAssertTrue(MeViewModel.WebDAVAutoSyncOutcome.skipped.backgroundTaskSucceeded)
        XCTAssertFalse(MeViewModel.WebDAVAutoSyncOutcome.failed.backgroundTaskSucceeded)
    }
}
