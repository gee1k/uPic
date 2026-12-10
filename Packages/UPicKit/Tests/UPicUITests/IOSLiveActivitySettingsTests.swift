#if os(iOS)
import Foundation
import XCTest
@testable import UPicUI

final class IOSLiveActivitySettingsTests: XCTestCase {
    @MainActor func testSystemAuthorizationResolutionUpdatesStateAndNotifiesObserver() {
        let settings = IOSLiveActivitySettings(monitorSystem: false)
        XCTAssertNil(settings.systemActivitiesEnabled)
        XCTAssertFalse(settings.areActivitiesEnabled)

        var observed: [Bool] = []
        settings.onSystemEnablementResolved = { observed.append($0) }

        settings.applySystemAuthorization(true)
        XCTAssertEqual(settings.systemActivitiesEnabled, true)
        XCTAssertTrue(settings.areActivitiesEnabled)
        XCTAssertEqual(observed, [true])

        settings.applySystemAuthorization(false)
        XCTAssertEqual(settings.systemActivitiesEnabled, false)
        XCTAssertFalse(settings.areActivitiesEnabled)
        XCTAssertEqual(observed, [true, false])
    }
}
#endif
