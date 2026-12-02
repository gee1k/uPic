# Share result component acceptance

This standalone app presents the real internal `ShareJobStatusView` with two synthetic terminal jobs. Their long filenames have the same prefix and different suffixes. The iOS host uses a native Form at accessibility size 5; the macOS host uses a native ScrollView with enlarged body text. It creates no AppModel, library, network session, entitlement manager, keychain item, or clipboard access. The copy closure only increments a visible synthetic counter.

`SharePresentationUITests` launches this app through XCUITest. It requires separate filename/status elements, exact complete semantic text, multiline filename geometry, and fully visible frames. The macOS viewport is the native window; noninteractive static text need not be a pointer target. The copy button must be hittable on both platforms and at least 44 points on iOS. Failed jobs have no copy action, and successful synthetic actions must show acknowledgement. It attaches actual `XCUIScreen` screenshots and the application's accessibility snapshot. This is component acceptance, not proof that a system share extension launches or that upload/clipboard integration succeeds.

The macOS host also supports `--share-panel-preview` for the actual compact result panel (460 × 300 points by default) and `--history-panel-preview` for the actual history detail panel. Share preview accepts `--long-name` and `--mixed-results`; both previews accept `--light-appearance` and otherwise use dark appearance. These previews remain synthetic and create no `AppModel`. The host declares English and Simplified Chinese bundle localizations so native language selection also applies to package strings.

The additional macOS UI tests check that a single result exposes exactly one copy action, footer actions stay hittable, complete history text visibly wraps, and its copy/share/browser/close controls are visible. The browser action is a native accessibility link. Current acceptance results and their boundary are recorded in [panels and file-selection recovery](../../docs/validation/panels-and-file-picker.md).

## Target wiring

Create the following application targets without the shipping `Shared` template or shipping entitlements:

| Target | Platform | Bundle ID |
| --- | --- | --- |
| `uPic-iOS-ComponentReview` | iOS | `com.svend.uPic.ios.componentreview` |
| `uPic-macOS-ComponentReview` | macOS | `com.svend.uPic.macos.componentreview` |

Both use sources `Tests/PresentationHost/App` and `Tests/PresentationHost/Shared`, package products `UPicUI` and `UPicDomain`, minimum OS 26, generated Info.plist, `ENABLE_TESTABILITY: YES`, and `SKIP_INSTALL: YES`. The iOS app supports device families 1 and 2. Build with the existing `Debug-ShareTesting` configuration so `@testable import UPicUI` accesses the actual production component. Preserve the `Debug-` prefix and verify `-DDEBUG` in both the app and package compiler invocations.

Create matching `bundle.ui-testing` targets `uPic-iOS-PresentationUITests` and `uPic-macOS-PresentationUITests`. Each uses sources `Tests/PresentationHost/UITests` and `Tests/PresentationHost/Shared`, depends only on its matching ComponentReview app, and sets `TEST_TARGET_NAME` to that app. Use bundle IDs `com.svend.uPic.ios.presentationuitests` and `com.svend.uPic.macos.presentationuitests`. No shared-container entitlement or fixture environment is needed. Each independent scheme builds its matching app and test target, tests in `Debug-ShareTesting`, and disables parallel test execution. No StoreKit configuration or shipping app belongs in these schemes.

## Earlier evidence and test boundary

Round28 independently passed on both platforms after adding the explicit failed-upload status: macOS 7.956 seconds and iOS 14.198 seconds. The actual native accessibility elements expose both complete filenames, the failure warning and full error, and independent successful-copy acknowledgement. Results are `.build/TestResults/Autopolish-Mac-SharePresentation-Round28` and `.build/TestResults/Autopolish-iOS-SharePresentation-Round28`; screenshots and AX snapshots are exported under the corresponding `.build/UIEvidence` directories. The earlier failed runs remain available and are not counted as passes.

The original hosted unit-test AX collector failed on both platforms in Round20. The native PNG attachments showed rendered, wrapped filenames, but that particular in-process traversal retrieved none of the requested identifiers. This is not evidence that the production component is inaccessible, nor proof of a particular SwiftUI lazy-loading cause.

The failed runs remain in `.build/TestResults/Autopolish-iOS-SharePresentation-Round20.xcresult` and `.build/TestResults/Autopolish-Mac-SharePresentation-Round20.xcresult`. Logs are `/tmp/upic-autopolish-shareios-round20-ui.log` and `/tmp/upic-autopolish-sharemac-round20-ui.log`. The iOS attachments were exported to `.build/UIEvidence/Autopolish-iOS-SharePresentation-Round20`.

`Tests/Share/SharePresentationHostedTests.swift` now deliberately covers native host/image dimensions and PNG rendering only. Strict accessibility and visible-text geometry assertions moved to the standalone XCUITest; they were not replaced by a synthetic geometry or accessibility implementation. Standalone typechecking does not count as a passed runtime acceptance run.
