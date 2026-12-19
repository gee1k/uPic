# Local Apple trial and purchase verification

The current development build uses a **7-day zero-price non-consumable trial**
and a separate **permanent Pro non-consumable**. There is no Keychain trial grant
or subscription. Trial eligibility and its original start date come from verified
Apple transactions; restoring an expired trial does not grant another week.

## Configurations and isolation

| Platform | Test scheme | Bundled configuration | Products |
| --- | --- | --- | --- |
| iOS | `uPic-iOS-StoreKit` | `ProFixture.storekit` | `com.svend.uPic.ios.pro`, `com.svend.uPic.ios.trial7` |
| macOS | `uPic-macOS-StoreKit` | `MacProFixture.storekit` | `com.svend.uPic.macos.pro`, `com.svend.uPic.macos.trial7` |

These files are test data. `0.01` is a sentinel price, not release pricing. The
strict hosted preflight requires both exact IDs, non-consumable types, prices
`0.01` / `0`, display names `uPic Pro TEST FIXTURE` / `7-day Trial TEST FIXTURE`,
a throwing StoreKitTest control call, and an empty local transaction store. Any
mismatch aborts before purchasing; production products are never used as a fallback.
Only test bundles include the files. Ordinary `uPic-macOS` / `uPic-iOS` Run
schemes and Release archives do not select or bundle them. The dedicated
StoreKit and trial UI schemes select a fixture in their Run action so the
launched application uses the local testing environment, including during UI
tests. Use the ordinary app schemes when checking real sandbox products.

The StoreKit host runs serially, in an isolated DEBUG library and credential
namespace. `UPIC_LIVE_ICLOUD_TEST=1` suppresses app-start monitoring before the
fixture takes control; it does not grant access. The first strict preflight
establishes a single hosted `SKTestSession`, reused with empty transactions and
default options for every later case. Production observation is also process-wide:
each test's async teardown unsubscribes its adapters, cancels and awaits their
scans, drains already-delivered transaction completion, then resets the shared
test store. It does not cancel and rebuild Apple's update iterator per case.
Control-plane purchases are independently
awaited in verified `currentEntitlements` before snapshot/refund assertions.

```sh
xcodebuild test -project uPic.xcodeproj -scheme uPic-macOS-StoreKit \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/Apple-Trial-Mac -parallel-testing-enabled NO

xcodebuild test -project uPic.xcodeproj -scheme uPic-iOS-StoreKit \
  -destination 'platform=iOS Simulator,id=YOUR_SIMULATOR_ID' \
  -derivedDataPath .build/Apple-Trial-iOS -parallel-testing-enabled NO
```

After any fixture setup failure, first run only
`EntitlementsStoreKitTests/testOnlyPreflightVerifiesLocalFixtureWithoutPurchasing`.
Keep the preflight protection enabled. UI runner and hosted app StoreKit query
contexts differ; UI tests must verify the actual app's product metadata before
pressing a purchase button, rather than infer it from the runner's product lookup.

## Current functional coverage

The shared 20-case suite covers no-purchase preflight, direct permanent purchase,
permanent restore/refund, explicit trial acquisition, restored original trial
time, expiry without restart followed by upgrade, revoked trial, cancelled trial
and retry, pending approval, 20 concurrent post-refund refreshes, and independent
Trial/Pro revocation when both products exist. It also checks a shared Keychain
reader with no StoreKit purchase entry, expired trial propagation, and stopping
one observer while another still receives approval/refund. A new subscriber must
query Apple's current ownership rather than receive replayed hub state.
The reader tests use the signed host's real shared access group and a random
service; they do not replace separate-process Share Extension acceptance.
The suite checks verified `.xcode` transactions, not only a local UI flag.
After a verified direct purchase, clearing only the test session's history
models a missing record on the same device. The app and Share retain access
for up to 30 days from the last verification. Relaunch and an empty restore
must leave the deadline unchanged. Test a new vault, a missing trial, a refund
while closed, and a subsequent successful restore separately. This simulates
the StoreKit result, not a switch between two real Apple Accounts.
Simulated AppTransaction outages must suspend access without erasing the
deadline. Reopening and retrying with a signed app transaction must restore
the original deadline in the app and Share. On macOS the tests explicitly
sync local SKTestSession changes after preflight, because the test daemon can
accept a command without publishing the resulting transaction. This does not
refresh the entitlement model. Listener tests still require delivery through
Transaction.updates. Production uses AppStore.sync only for a user-initiated restore.
Pure policy tests cover the exact 7- and 30-day boundaries, clock rollback,
ownership type, mismatched environments and older snapshots without purchase evidence.

Current engineering and release status is recorded in
[project status](../../docs/STATUS.md).
App Store Connect setup, real sandbox products, distribution profiles, and
TestFlight acceptance are separate steps documented in
[the release handoff](../../docs/release/app-store-connect.md).

## Historical evidence

The following reports predate the new trial product. Their one-product counts and
older development trial behavior describe those runs only.

## Verified local result (2026-10-03)

The dedicated `uPic StoreKit iOS27` simulator, with no Apple Account signed in,
(`EC283AED-A04E-4F84-9E2C-29413CC84645`, iOS 27.0 build `24A434`) passed the new
preflight-only case and all three transaction cases. The host was rebuilt in
`.build/StoreKit-Diagnostics` with the project's default signing; neither the
fixture, signing settings, production purchase logic, nor project scheme was
changed to obtain this result. The first build encountered a separately added
App Intent source that had not yet entered the generated project; the normal
project regeneration resolved that compile error before any test ran.

The preflight recorded storefront `USA`, locale `en_US`, zero local transactions
after clearing, and exactly one product with the existing Pro ID,
`Non-Consumable` type, exact decimal price `0.01`, and display name
`uPic Pro TEST FIXTURE`. Each transaction case repeated the full preflight.

| Case | Observed result |
| --- | --- |
| Permanent purchase | Production `Entitlements.purchase()` granted Pro and upload access without starting a trial; the verified transaction used the Xcode environment and had no expiration. |
| Restore | A fresh `Entitlements` instance restored the fixture purchase with the same original transaction ID; the fixture purchase used the Xcode environment. |
| Refund | The production `Transaction.updates` listener removed Pro without an explicit refresh; a subsequent restore did not regrant it. |

Evidence:

- `.build/TestResults/StoreKit-Preflight-Build-2.xcresult` and `/tmp/upic-storekit-preflight-build-2.log`: build-for-testing passed.
- `.build/TestResults/StoreKit-OnlyPreflight-1.xcresult` and `/tmp/upic-storekit-only-preflight-1.log`: one preflight case passed, without a purchase call.
- `.build/TestResults/StoreKit-Local-Flows-1.xcresult` and `/tmp/upic-storekit-local-flows-1.log`: three cases passed, zero failed or skipped; `xcresulttool` independently reported `Passed`.

Execution used the generated
`.build/StoreKit-Diagnostics/Build/Products/uPic-iOS-StoreKit_iphonesimulator27.0-arm64-x86_64.xctestrun`
with `test-without-building`, `-parallel-testing-enabled NO`, and
`-collect-test-diagnostics never`. The device was `Shutdown` after completion.
No real purchase, signed-in account, production price change, or App Store
Connect operation was involved. The earlier setup failure did not recur; its
original cause remains unknown because its combined guard did not capture the
failed predicate. These local passes do not establish production or sandbox
account restoration, real legacy purchase migration, or cross-platform ownership.

## Observed local result (2026-10-02)

The hosted target compiled and launched on the configured iOS simulator. All three
tests failed during fixture setup: StoreKitTest logged `SKInternalErrorDomain 3`
while saving configuration, resetting overrides, and clearing transactions. An
earlier signed run also reported `notEntitled` from its local test purchase API.
Simulator ad-hoc signing and explicit selection of the test scheme's fixture did
not resolve this environment failure. The final run aborted all cases at the
fixture name/price check before their transaction flows.

The failure is not a successful purchase/restore/refund validation. Evidence:
`.build/StoreKit-Tests-Fixture.xcresult` and `/tmp/upic-storekit-test-fixture.log`.
No App Store Connect configuration or production price was changed.

After Xcode account recovery, the previous device no longer existed. A dedicated
`uPic StoreKit iPhone 17 Pro Max` simulator was created on the installed iOS 26.5
runtime (`5D0810E7-2727-4411-AFA8-7BF6ABD290AD`), without signing into an account or
changing other devices. The tests compiled and launched again, but all three
still stopped at the fixture preflight. The exported `storekitd` log identified
the rejection precisely: `com.svend.uPic.ios is not installed for development`.
The resolved Debug settings already enabled testability and base entitlement
injection. A targeted rerun requested `CODE_SIGN_IDENTITY=Apple Development`, but
Xcode still used "Sign to Run Locally" for all simulator signing steps and failed
at the same fixture preflight. This did not validate certificate-based signing
as a fix. No production entitlement or product setting was changed to work around
the failure.

The latest evidence is `.build/TestResults/StoreKit-Polish.xcresult` and
`.build/TestResults/StoreKit-Polish-DevelopmentSignature.xcresult`; logs are
`/tmp/upic-storekit-polish.log`, `/tmp/upic-storekit-development-signature.log`, and
`/tmp/upic-storekit-first-failure.log`. These are environment/test-host failures,
not successful validation of permanent purchase, restore, or refund handling.

## Independent iOS 27 verification (2026-10-02)

A new `uPic StoreKit iOS27` iPhone 18 Pro simulator used iOS 27.0 (`24A434`),
device ID `EC283AED-A04E-4F84-9E2C-29413CC84645`. No Apple Account was configured
on it, and existing iCloud test devices were not changed. This run used default
project signing, a new DerivedData directory, and no entitlement changes:

```sh
xcodebuild test -project uPic.xcodeproj -scheme uPic-iOS-StoreKit \
  -destination 'platform=iOS Simulator,id=EC283AED-A04E-4F84-9E2C-29413CC84645' \
  -derivedDataPath .build/Native-StoreKit27 \
  -resultBundlePath .build/TestResults/StoreKit-iOS27-Purchase.xcresult \
  -parallel-testing-enabled NO -collect-test-diagnostics never \
  -only-testing:uPic-iOS-StoreKitTests/EntitlementsStoreKitTests/testPermanentPurchaseUnlocksWithoutStartingTrial
```

The target built and launched, but the single test failed after 4.173 seconds at
`EntitlementsStoreKitTests.swift:25` with `UPicStoreKitFixtureNotActive` (exit 65).
The throwing StoreKitTest control call and product lookup returned; the combined
fixture price/name/empty-transactions guard failed. The current assertion does
not identify which of those three predicates failed. No purchase was attempted,
and restore/refund tests were not run after this prerequisite failed.

The console also logged a Storefront `StoreKitInternalError.unknown` with
environment `Sandbox`. It did not contain the earlier
`not installed for development` or `SKInternalErrorDomain 3` messages, so this
run does not establish that the earlier development-installation rejection
recurred. Xcode had already shut down the test device when post-run log collection
was attempted; its final `Shutdown` state was verified, with no same-name test
clones present. The device and all evidence were retained.

Evidence: `.build/TestResults/StoreKit-iOS27-Purchase.xcresult`,
`/tmp/upic-storekit-ios27-purchase.log`, and
`/tmp/upic-storekit-ios27-summary.json`. The unsuccessful post-run service-log
request is recorded in `/tmp/upic-storekit-ios27-storekitd.log`; it contains only
the device-not-booted error, not a StoreKit diagnosis. Local purchase, restore,
and refund behavior remains unverified.

References: [StoreKit testing setup](https://developer.apple.com/documentation/xcode/setting-up-storekit-testing-in-xcode),
[SKTestSession](https://developer.apple.com/documentation/storekittest/sktestsession).
