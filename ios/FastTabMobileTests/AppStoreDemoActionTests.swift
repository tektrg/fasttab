#if DEBUG
import XCTest
import FastTabSync
@testable import FastTabMobile

/// Demo mode: phone → Mac actions show the normal success wording, never "sync is off".
final class AppStoreDemoActionTests: XCTestCase {
    func testDemoMacActionsUseNormalSuccessWording() {
        XCTAssertEqual(AppStoreDemo.macResult(.closeTab), "Closed on your Mac")
        XCTAssertEqual(AppStoreDemo.macResult(.deleteBookmark), "Bookmark deleted on your Mac")
        XCTAssertFalse(AppStoreDemo.macResult(.closeTab).contains("sync is off"))
    }
}
#endif
