import UPicLocalization
import Foundation
import XCTest
import UPicDomain
import UPicPlugins
@testable import UPicUI

final class UploadSelectionTests: XCTestCase {
    @MainActor func testExternalEventKeepsTargetWhenSelectionChangesBeforeTaskStarts() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin()
        let model = fixture.model
        let unavailable = try await fixture.destination("Target at event", pluginID: "not.installed.plugin")
        let ready = try await fixture.destination("Later visible target")
        await fixture.select(unavailable)
        let file = fixture.directory.appendingPathComponent("external-event.txt")
        let bytes = Data("Synthetic event bytes".utf8)
        try bytes.write(to: file)
        let admission = try XCTUnwrap(model.requestExternalUpload([file]))
        // No suspension between the system event and changing visible selection.
        model.selectedDestinationID = ready.id
        let ids = await admission.value
        XCTAssertTrue(ids.isEmpty)
        XCTAssertEqual(model.selectedDestinationID, ready.id)
        XCTAssertEqual(model.error, L10n.tr("请先在插件管理中恢复上传目标所需的插件。"))
        XCTAssertFalse(model.showPro, "Fix the event's unavailable plugin before asking to buy access")
        XCTAssertTrue(model.jobs.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    @MainActor func testIncompleteTargetIsRejectedBeforePurchaseOrFileStaging() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin(fields: [PluginField(id: "token", label: "Token", type: .secret, required: true)])
        let model = fixture.model
        let incomplete = try await fixture.destination("Missing required token")
        await fixture.select(incomplete)
        let nonexistent = fixture.directory.appendingPathComponent("never-read.txt")
        let ids = await model.upload([nonexistent])
        XCTAssertTrue(ids.isEmpty)
        XCTAssertEqual(model.error, L10n.tr("请先补全上传目标的连接信息。"))
        XCTAssertFalse(model.showPro)
        XCTAssertTrue(model.jobs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: nonexistent.path))
    }

    @MainActor func testExternalCapturePreflightDoesNotCollectContentWithoutAccess() async throws {
        let fixture = try PickerFixture(allowed: false); defer { fixture.clean() }
        try await fixture.installPlugin()
        let model = fixture.model
        let target = try await fixture.destination("Screenshot requires access first")
        await fixture.select(target)
        let selection = try XCTUnwrap(model.captureUploadSelection())
        let mayCollectContent = await model.authorizeFilePreparation(selection)
        XCTAssertFalse(mayCollectContent)
        XCTAssertTrue(model.showPro)
        XCTAssertEqual(fixture.access.calls, 1)
        XCTAssertFalse(model.showFilePicker, "An external capture uses preflight without opening Files")
        XCTAssertTrue(model.jobs.isEmpty)
    }

    @MainActor func testCancelledExternalCaptureWaitRejectsLateAnswerWithoutAffectingNewCapture() async throws {
        let fixture = try PickerFixture(held: true); defer { fixture.clean() }
        try await fixture.installPlugin()
        let model = fixture.model
        let first = try await fixture.destination("Cancelled capture")
        let second = try await fixture.destination("Next capture")
        await fixture.select(first)
        let oldSelection = try XCTUnwrap(model.captureUploadSelection())
        var oldResult: Bool?
        let old = Task { oldResult = await model.authorizeFilePreparation(oldSelection) }
        try await fixture.access.waitForCalls(1)
        old.cancel()
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while oldResult == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        guard let oldResult else {
            fixture.access.completeNext(false)
            await old.value
            XCTFail("Cancelling capture must finish its wait before the shared access request returns")
            return
        }
        XCTAssertFalse(oldResult)
        await old.value

        model.selectedDestinationID = second.id
        let nextSelection = try XCTUnwrap(model.captureUploadSelection())
        let next = Task { await model.authorizeFilePreparation(nextSelection) }
        try await fixture.access.waitForCalls(2)
        fixture.access.completeNext(false) // Obsolete StoreKit-style completion.
        fixture.access.completeNext(true)
        let nextResult = await next.value
        XCTAssertTrue(nextResult)
        XCTAssertFalse(model.showPro, "The cancelled request's late denial cannot present purchase UI")
        XCTAssertEqual(oldSelection.destination.id, first.id)
        XCTAssertEqual(nextSelection.destination.id, second.id)
        XCTAssertEqual(model.selectedDestinationID, second.id)
        XCTAssertFalse(model.showFilePicker)
        XCTAssertTrue(model.jobs.isEmpty)
    }

    @MainActor func testExplicitlyClearedSelectionRejectsFilesAndDirectUploadWithoutAccess() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin()
        let model = fixture.model
        let target = try await fixture.destination("Default must not be hidden")
        let generation = try await model.store.accountGeneration()
        try await model.store.updatePreferences(changes: [.defaultDestinationID(target.id)], expectedGeneration: generation)
        await model.prepareAutomaticSync()
        XCTAssertEqual(model.selectedDestinationID, target.id)
        XCTAssertTrue(model.canUploadToSelectedDestination)

        model.selectedDestinationID = nil
        await model.refresh()
        XCTAssertNil(model.selectedDestinationID, "Periodic refresh must preserve the visible unselected state")
        XCTAssertNil(model.captureUploadSelection())
        XCTAssertFalse(model.canUploadToSelectedDestination)
        XCTAssertNil(model.requestFileSelection())
        XCTAssertNil(model.requestExternalUpload([fixture.directory.appendingPathComponent("no-selection.txt")]))
        let file = fixture.directory.appendingPathComponent("public-fixture.txt")
        let bytes = Data("Only a local synthetic file".utf8)
        try bytes.write(to: file)
        let admitted = await model.upload([file])
        XCTAssertTrue(admitted.isEmpty)
        XCTAssertEqual(model.error, L10n.tr("请先添加并选择一个上传目标。"))
        XCTAssertEqual(fixture.access.calls, 0)
        XCTAssertFalse(model.showFilePicker)
        XCTAssertFalse(model.showPro)
        XCTAssertTrue(model.jobs.isEmpty)
        let persisted = try await model.store.snapshot(expectedGeneration: generation)
        XCTAssertTrue(persisted.jobs.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), bytes, "Rejection must not alter the input file")
    }

    @MainActor func testFirstSyncedDestinationsSelectDefaultOrFirstAndRespectLaterDeselection() async throws {
        for useDefault in [true, false] {
            let fixture = try PickerFixture(); defer { fixture.clean() }
            let model = fixture.model
            await model.refresh()
            XCTAssertTrue(model.destinations.isEmpty)
            let generation = try XCTUnwrap(model.snapshotGeneration)
            _ = try await fixture.destination("First")
            let preferred = try await fixture.destination("Preferred")
            if useDefault {
                try await model.store.updatePreferences(changes: [.defaultDestinationID(preferred.id)], expectedGeneration: generation)
            }
            await model.refresh()
            XCTAssertEqual(model.selectedDestinationID, useDefault ? preferred.id : model.destinations.first?.id)
            model.selectedDestinationID = nil
            _ = try await fixture.destination("Later")
            await model.refresh()
            XCTAssertNil(model.selectedDestinationID)
        }
    }

    @MainActor func testColdPreparationSelectsExistingDefaultOrFirstWhenDefaultIsMissing() async throws {
        for missingDefault in [false, true] {
            let fixture = try PickerFixture(); defer { fixture.clean() }
            try await fixture.installPlugin()
            let model = fixture.model
            let first = try await fixture.destination("First")
            let preferred = try await fixture.destination("Default")
            let generation = try await model.store.accountGeneration()
            try await model.store.updatePreferences(changes: [.defaultDestinationID(missingDefault ? UUID() : preferred.id)],
                                                    expectedGeneration: generation)
            XCTAssertNil(model.snapshotGeneration)
            XCTAssertNil(model.captureUploadSelection())
            XCTAssertFalse(model.canUploadToSelectedDestination)
            // This is the same preparation used by cold-launch file ingress,
            // without starting monitoring, StoreKit, or an upload.
            await model.prepareAutomaticSync()
            XCTAssertEqual(model.selectedDestinationID, missingDefault ? first.id : preferred.id)
            XCTAssertEqual(model.captureUploadSelection()?.generation, generation)
            XCTAssertTrue(model.canUploadToSelectedDestination)
            XCTAssertEqual(fixture.access.calls, 0)
        }
    }

    @MainActor func testDeletedSelectionUsesDefaultBeforeFirstAndKeepsValidExplicitChoice() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin()
        let model = fixture.model
        let first = try await fixture.destination("First")
        let preferred = try await fixture.destination("Default")
        let current = try await fixture.destination("Current")
        let generation = try await model.store.accountGeneration()
        try await model.store.updatePreferences(changes: [.defaultDestinationID(preferred.id)], expectedGeneration: generation)
        await fixture.select(current)
        await model.refresh()
        XCTAssertEqual(model.selectedDestinationID, current.id, "A valid selection takes precedence over the default")

        try await model.store.deleteDestination(id: current.id, expectedGeneration: generation)
        await model.refresh()
        XCTAssertEqual(model.selectedDestinationID, preferred.id)
        XCTAssertEqual(model.captureUploadSelection()?.destination.id, preferred.id)
        try await model.store.deleteDestination(id: preferred.id, expectedGeneration: generation)
        await model.refresh()
        XCTAssertEqual(model.selectedDestinationID, first.id)
        XCTAssertEqual(model.captureUploadSelection()?.destination.id, first.id)
    }

    @MainActor func testUploadAvailabilityFollowsSelectedPluginWithoutSwitchingTargets() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin()
        let target = try await fixture.destination("Current")
        let model = fixture.model
        await fixture.select(target)
        XCTAssertTrue(model.canUploadToSelectedDestination)
        try await model.catalog.setEnabled(false, for: target.pluginID)
        await model.refresh(includePlugins: true)
        XCTAssertFalse(model.canUploadToSelectedDestination)
        XCTAssertEqual(model.selectedDestinationID, target.id)
        XCTAssertEqual(model.configurationState(for: target), .pluginDisabled)

        try await model.catalog.setEnabled(true, for: target.pluginID)
        let package = try await model.catalog.package(id: target.pluginID)
        try await model.catalog.setTrusted(package, trusted: false)
        await model.refresh(includePlugins: true)
        XCTAssertFalse(model.canUploadToSelectedDestination)
        XCTAssertEqual(model.selectedDestinationID, target.id)
        XCTAssertEqual(model.configurationState(for: target), .permissionNeeded)
        try await model.catalog.setTrusted(package, trusted: true)
        await model.refresh(includePlugins: true)
        XCTAssertTrue(model.canUploadToSelectedDestination)
    }

    @MainActor func testPreparationRejectsUnavailableOrChangedTargetsBeforeOfferingAccess() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        let model = fixture.model
        let target = try await fixture.destination("Preparation target", pluginID: "synthetic.missing")
        await fixture.select(target)
        let selection = try XCTUnwrap(model.captureUploadSelection())
        let missing = await model.authorizeFilePreparation(selection)
        XCTAssertFalse(missing)
        XCTAssertEqual(model.error, L10n.tr("请先在插件管理中恢复上传目标所需的插件。"))
        XCTAssertFalse(model.showPro)
        let request = try XCTUnwrap(model.requestFileSelection())
        await request.value
        XCTAssertFalse(model.showFilePicker)
        XCTAssertFalse(model.isPreparingFileSelection)
        XCTAssertNil(model.finishFileSelection())
        XCTAssertEqual(fixture.access.calls, 0)

        var changed = target
        changed.configuration["endpoint"] = "https://changed.example.invalid"
        _ = try await model.store.saveDestination(changed, intent: .update(expectedRevision: target.revision), expectedGeneration: selection.generation)
        let stale = await model.authorizeFilePreparation(selection)
        XCTAssertFalse(stale)
        XCTAssertEqual(model.error, L10n.tr("上传目标已更改，请重新选择。"))
        XCTAssertFalse(model.showPro)
        XCTAssertTrue(model.jobs.isEmpty)
    }

    @MainActor func testPickerPreflightKeepsPressedTargetRejectsDuplicatesAndConsumesOnce() async throws {
        let fixture = try PickerFixture(held: true); defer { fixture.clean() }
        try await fixture.installPlugin()
        let model = fixture.model
        let first = try await fixture.destination("Original target")
        let second = try await fixture.destination("Later target")
        await fixture.select(first)
        let generation = try XCTUnwrap(model.snapshotGeneration)
        let request = try XCTUnwrap(model.requestFileSelection())
        XCTAssertTrue(model.isPreparingFileSelection, "The button press must immediately expose pending feedback")
        XCTAssertFalse(model.showFilePicker, "Files must not open before access is checked")
        // Change selection immediately, before the preflight Task can run.
        model.selectedDestinationID = second.id
        XCTAssertNil(model.requestFileSelection())
        try await fixture.access.waitForCalls(1)
        XCTAssertNil(model.requestFileSelection())
        XCTAssertEqual(fixture.access.calls, 1)
        XCTAssertTrue(model.isPreparingFileSelection)
        fixture.access.completeNext(true)
        await request.value
        XCTAssertTrue(model.showFilePicker)
        XCTAssertFalse(model.isPreparingFileSelection)
        model.cancelFileSelectionRequest()
        XCTAssertTrue(model.showFilePicker, "Cancelling preflight after presentation must not dismiss or consume Files")
        XCTAssertNil(model.requestFileSelection())
        let captured = try XCTUnwrap(model.finishFileSelection())
        XCTAssertEqual(captured.destination, first)
        XCTAssertEqual(captured.generation, generation)
        XCTAssertFalse(model.showFilePicker)
        XCTAssertNil(model.finishFileSelection())
        let next = try XCTUnwrap(model.requestFileSelection())
        try await fixture.access.waitForCalls(2)
        fixture.access.completeNext(true)
        await next.value
        XCTAssertEqual(model.finishFileSelection()?.destination, second)
    }

    @MainActor func testNoAccessOffersProWithoutOpeningFilesOrCreatingJobs() async throws {
        let fixture = try PickerFixture(allowed: false); defer { fixture.clean() }
        try await fixture.installPlugin()
        let target = try await fixture.destination("No purchase or trial")
        await fixture.select(target)
        let request = try XCTUnwrap(fixture.model.requestFileSelection())
        await request.value
        XCTAssertEqual(fixture.access.calls, 1)
        XCTAssertTrue(fixture.model.showPro)
        XCTAssertFalse(fixture.model.showFilePicker)
        XCTAssertFalse(fixture.model.isPreparingFileSelection)
        XCTAssertNil(fixture.model.finishFileSelection())
        XCTAssertTrue(fixture.model.jobs.isEmpty)
    }

    @MainActor func testPresentedPickerCanBeCancelledAndReopenedRepeatedly() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin()
        let target = try await fixture.destination("Repeated picker cancellation")
        await fixture.select(target)
        let model = fixture.model
        var previousID: UUID?

        for _ in 0..<5 {
            let request = try XCTUnwrap(model.requestFileSelection())
            await request.value
            let requestID = try XCTUnwrap(model.presentedFileSelectionID)
            XCTAssertNotEqual(requestID, previousID)
            // The native panel consumes its own request for Cancel and Escape,
            // with no upload admitted because its selected URL array is empty.
            XCTAssertEqual(model.finishFileSelection(requestID: requestID)?.destination, target)
            XCTAssertFalse(model.showFilePicker)
            XCTAssertNil(model.presentedFileSelectionID)
            XCTAssertNil(model.finishFileSelection(requestID: requestID), "Completion is consumed once")
            previousID = requestID
        }
        XCTAssertEqual(fixture.access.calls, 5)
        XCTAssertTrue(model.jobs.isEmpty)
    }

    @MainActor func testLatePanelCallbackCannotConsumeLaterSelection() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin()
        let first = try await fixture.destination("Dismissed panel")
        let second = try await fixture.destination("New panel")
        let model = fixture.model
        await fixture.select(first)
        let old = try XCTUnwrap(model.requestFileSelection())
        await old.value
        let oldID = try XCTUnwrap(model.presentedFileSelectionID)
        _ = model.finishFileSelection(requestID: oldID)

        model.selectedDestinationID = second.id
        let current = try XCTUnwrap(model.requestFileSelection())
        await current.value
        let currentID = try XCTUnwrap(model.presentedFileSelectionID)
        XCTAssertNil(model.finishFileSelection(requestID: oldID))
        XCTAssertEqual(model.presentedFileSelectionID, currentID)
        XCTAssertTrue(model.showFilePicker)
        XCTAssertNil(model.requestFileSelection(), "The current panel keeps its reservation")
        XCTAssertEqual(model.finishFileSelection(requestID: currentID)?.destination, second)
        XCTAssertTrue(model.jobs.isEmpty)
    }

    @MainActor func testOldAccountPanelCallbackCannotDismissNewAccountPicker() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin()
        let model = fixture.model
        try await model.store.activateCloudAccount("synthetic-picker-account-A")
        let first = try await fixture.destination("Account A panel")
        await fixture.select(first)
        let old = try XCTUnwrap(model.requestFileSelection())
        await old.value
        let oldID = try XCTUnwrap(model.presentedFileSelectionID)
        let oldGeneration = try XCTUnwrap(model.snapshotGeneration)

        try await model.store.activateCloudAccount("synthetic-picker-account-B")
        let second = try await fixture.destination("Account B panel")
        await fixture.select(second)
        let current = try XCTUnwrap(model.requestFileSelection())
        await current.value
        let currentID = try XCTUnwrap(model.presentedFileSelectionID)
        XCTAssertNil(model.finishFileSelection(requestID: oldID))
        XCTAssertEqual(model.presentedFileSelectionID, currentID)
        let selection = try XCTUnwrap(model.finishFileSelection(requestID: currentID))
        XCTAssertEqual(selection.destination, second)
        XCTAssertEqual(selection.generation, model.snapshotGeneration)
        XCTAssertNotEqual(selection.generation, oldGeneration)
        XCTAssertTrue(model.jobs.isEmpty)
    }

    @MainActor func testStaleRevisionAtPressDoesNotStartEntitlementCheckOrOpenFiles() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin()
        let target = try await fixture.destination("Old snapshot")
        await fixture.select(target)
        var changed = target; changed.name = "Changed in another window"
        _ = try await fixture.model.store.saveDestination(changed, intent: .update(expectedRevision: target.revision),
            expectedGeneration: XCTUnwrap(fixture.model.snapshotGeneration))
        let request = try XCTUnwrap(fixture.model.requestFileSelection())
        await request.value
        XCTAssertEqual(fixture.access.calls, 0)
        XCTAssertFalse(fixture.model.showFilePicker)
        XCTAssertEqual(fixture.model.error, L10n.tr("上传目标已更改，请重新选择。"))
        XCTAssertNil(fixture.model.finishFileSelection())
    }

    @MainActor func testEditedOrDeletedTargetDuringAccessCheckCannotOpenFiles() async throws {
        for delete in [false, true] {
            let fixture = try PickerFixture(held: true); defer { fixture.clean() }
            try await fixture.installPlugin()
            let target = try await fixture.destination("Pending target")
            await fixture.select(target)
            let generation = try XCTUnwrap(fixture.model.snapshotGeneration)
            let request = try XCTUnwrap(fixture.model.requestFileSelection())
            try await fixture.access.waitForCalls(1)
            if delete { try await fixture.model.store.deleteDestination(id: target.id, expectedGeneration: generation) }
            else {
                var changed = target; changed.name = "Edited while StoreKit waits"
                _ = try await fixture.model.store.saveDestination(changed, intent: .update(expectedRevision: target.revision), expectedGeneration: generation)
            }
            // No model.refresh: preflight must discover the durable change itself.
            fixture.access.completeNext(true)
            await request.value
            XCTAssertFalse(fixture.model.showFilePicker)
            XCTAssertFalse(fixture.model.showPro)
            XCTAssertEqual(fixture.model.error, L10n.tr("上传目标已更改，请重新选择。"))
            XCTAssertNil(fixture.model.finishFileSelection())
            XCTAssertTrue(fixture.model.jobs.isEmpty)
        }
    }

    @MainActor func testAccountChangeInvalidatesOpenPickerWithoutBorrowingNewAccount() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin()
        let model = fixture.model
        try await model.store.activateCloudAccount("synthetic-account-A")
        let destination = try await fixture.destination("Account A target")
        await fixture.select(destination)
        let generation = try XCTUnwrap(model.snapshotGeneration)
        let request = try XCTUnwrap(model.requestFileSelection())
        await request.value
        XCTAssertTrue(model.showFilePicker)
        try await model.store.activateCloudAccount("synthetic-account-B")
        await model.refresh()
        XCTAssertNotEqual(model.snapshotGeneration, generation)
        XCTAssertFalse(model.showFilePicker)
        XCTAssertNil(model.finishFileSelection())
        XCTAssertTrue(model.destinations.isEmpty)
    }

    @MainActor func testLateAccessResultAfterAToBToADoesNotOpenFilesOrPro() async throws {
        let fixture = try PickerFixture(held: true); defer { fixture.clean() }
        try await fixture.installPlugin()
        let model = fixture.model
        try await model.store.activateCloudAccount("synthetic-account-A")
        let destination = try await fixture.destination("Old account generation")
        await fixture.select(destination)
        let generation = try XCTUnwrap(model.snapshotGeneration)
        let request = try XCTUnwrap(model.requestFileSelection())
        try await fixture.access.waitForCalls(1)
        try await model.store.activateCloudAccount("synthetic-account-B")
        try await model.store.activateCloudAccount("synthetic-account-A")
        fixture.access.completeNext(false)
        await request.value
        XCTAssertNotEqual(model.snapshotGeneration, generation)
        XCTAssertFalse(model.showFilePicker)
        XCTAssertFalse(model.showPro, "An obsolete access result must not present purchase UI")
        XCTAssertNil(model.finishFileSelection())
    }

    @MainActor func testCancellingPendingSelectionRejectsLateResultWithoutClearingNewRequest() async throws {
        let fixture = try PickerFixture(held: true); defer { fixture.clean() }
        try await fixture.installPlugin()
        let first = try await fixture.destination("Cancelled target")
        let second = try await fixture.destination("New target")
        let model = fixture.model
        await fixture.select(first)
        let old = try XCTUnwrap(model.requestFileSelection())
        try await fixture.access.waitForCalls(1)
        XCTAssertTrue(model.isPreparingFileSelection)
        model.cancelFileSelectionRequest()
        XCTAssertFalse(model.isPreparingFileSelection)
        XCTAssertTrue(old.isCancelled)
        XCTAssertNil(model.finishFileSelection(), "An unauthorized pending request cannot be consumed")
        await old.value // Cancellation must release the wait before StoreKit returns.
        model.selectedDestinationID = second.id
        let current = try XCTUnwrap(model.requestFileSelection())
        XCTAssertTrue(model.isPreparingFileSelection)
        try await fixture.access.waitForCalls(2)
        fixture.access.completeNext(false)
        await Task.yield()
        XCTAssertFalse(model.showFilePicker)
        XCTAssertFalse(model.showPro)
        XCTAssertTrue(model.isPreparingFileSelection, "The late old completion must preserve new pending feedback")
        XCTAssertNil(model.requestFileSelection(), "The late old completion cannot clear the new token")
        fixture.access.completeNext(true)
        await current.value
        XCTAssertTrue(model.showFilePicker)
        XCTAssertFalse(model.isPreparingFileSelection)
        XCTAssertEqual(model.finishFileSelection()?.destination, second)
        XCTAssertNil(model.finishFileSelection())
    }

    @MainActor func testObservedAccountChangeCancelsPendingAccessBeforeItReturns() async throws {
        let fixture = try PickerFixture(held: true); defer { fixture.clean() }
        try await fixture.installPlugin()
        let model = fixture.model
        try await model.store.activateCloudAccount("synthetic-account-A")
        let first = try await fixture.destination("Old account")
        await fixture.select(first)
        let old = try XCTUnwrap(model.requestFileSelection())
        try await fixture.access.waitForCalls(1)
        try await model.store.activateCloudAccount("synthetic-account-B")
        await model.refresh()
        await old.value // Account invalidation cancels the wait, not shared StoreKit work.
        XCTAssertTrue(old.isCancelled)
        XCTAssertFalse(model.isPreparingFileSelection)
        XCTAssertFalse(model.showFilePicker)
        let second = try await fixture.destination("New account")
        await fixture.select(second)
        let current = try XCTUnwrap(model.requestFileSelection())
        XCTAssertTrue(model.isPreparingFileSelection)
        try await fixture.access.waitForCalls(2)
        fixture.access.completeNext(false)
        await Task.yield()
        XCTAssertFalse(model.showPro)
        XCTAssertFalse(model.showFilePicker)
        XCTAssertTrue(model.isPreparingFileSelection)
        fixture.access.completeNext(true)
        await current.value
        XCTAssertFalse(model.isPreparingFileSelection)
        let selection = try XCTUnwrap(model.finishFileSelection())
        XCTAssertEqual(selection.destination, second)
        XCTAssertEqual(selection.generation, model.snapshotGeneration)
    }

    @MainActor func testFilePickerDismissedWithoutCompletionReleasesReservationAndPreservesNormalCompletion() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin()
        let target = try await fixture.destination("Dismissed without completion")
        await fixture.select(target)
        let model = fixture.model

        // Case 1: SwiftUI flips showFilePicker false without calling onCompletion/onCancellation;
        // waiting past the grace window releases the reservation so a second tap succeeds.
        let first = try XCTUnwrap(model.requestFileSelection())
        await first.value
        XCTAssertTrue(model.showFilePicker)
        XCTAssertNotNil(model.presentedFileSelectionID)

        model.showFilePicker = false
        model.handleFilePickerDismissed(graceDuration: .milliseconds(25))
        try await Task.sleep(for: .milliseconds(60))

        let second = try XCTUnwrap(model.requestFileSelection(), "A dismissed fileImporter without completion must not deadlock future taps")
        await second.value
        XCTAssertTrue(model.showFilePicker)

        // Case 2: Re-tapping immediately after dismiss (even before the grace window elapses)
        // releases the stale reservation right away and reopens the picker.
        model.showFilePicker = false
        model.handleFilePickerDismissed(graceDuration: .milliseconds(500))
        let third = try XCTUnwrap(model.requestFileSelection(), "Immediate re-tap after silent dismissal must succeed")
        await third.value
        XCTAssertTrue(model.showFilePicker)

        // Case 3: Normal file confirmation sets showFilePicker = false right before onCompletion.
        // Calling finishFileSelection() synchronously inside onCompletion still consumes the selection.
        model.showFilePicker = false
        model.handleFilePickerDismissed(graceDuration: .milliseconds(150))
        let confirmed = try XCTUnwrap(model.finishFileSelection(), "Normal completion firing after isPresented=false must keep captured selection")
        XCTAssertEqual(confirmed.destination, target)
        XCTAssertNil(model.finishFileSelection())

        // Case 4: Explicit onCancellation consumes reservation synchronously for immediate reopen.
        let fourth = try XCTUnwrap(model.requestFileSelection())
        await fourth.value
        _ = model.finishFileSelection() // Simulates .fileImporter(..., onCancellation:)
        let fifth = try XCTUnwrap(model.requestFileSelection())
        await fifth.value
        XCTAssertEqual(model.finishFileSelection()?.destination, target)
    }

    @MainActor func testPhotosPickerCancelClearsCapturedTargetAndNeverEmitsStaleNotice() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin()
        let target = try await fixture.destination("Photos target")
        await fixture.select(target)
        let model = fixture.model
        let lifecycle = PhotoSelectionLifecycle()
        lifecycle.dismissGraceDuration = .milliseconds(25)

        let auth = try XCTUnwrap(lifecycle.beginSelection(model: model))
        await auth.value
        XCTAssertTrue(lifecycle.showingPhotos)
        XCTAssertEqual(lifecycle.destination, target)
        XCTAssertEqual(lifecycle.generation, model.snapshotGeneration)

        // User cancels PhotosPicker without selecting items.
        lifecycle.showingPhotos = false
        let cleanup = lifecycle.handlePickerDismissed(itemsAreEmpty: { true })

        // Even an immediate destination edit after closing must not emit a bogus notice.
        var edited = target
        edited.name = "Renamed target"
        edited.revision = UUID()
        XCTAssertFalse(lifecycle.handleDestinationsChanged([edited], model: model))
        XCTAssertNil(model.uploadNotice)

        await cleanup?.value
        XCTAssertNil(lifecycle.destination)
        XCTAssertNil(lifecycle.generation)

        // Reopening PhotosPicker works immediately after cancellation.
        let reopen = try XCTUnwrap(lifecycle.beginSelection(model: model))
        await reopen.value
        XCTAssertTrue(lifecycle.showingPhotos)
        XCTAssertEqual(lifecycle.destination, target)
    }

    @MainActor func testPhotosPickerDismissBeforeSelectionDeliveryKeepsCapturedTarget() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin()
        let target = try await fixture.destination("Photos race target")
        await fixture.select(target)
        let model = fixture.model
        let expectedGeneration = try XCTUnwrap(model.snapshotGeneration)
        let lifecycle = PhotoSelectionLifecycle()
        lifecycle.dismissGraceDuration = .milliseconds(200)

        let auth = try XCTUnwrap(lifecycle.beginSelection(model: model))
        await auth.value
        XCTAssertTrue(lifecycle.showingPhotos)

        // Real iOS ordering: PhotosPicker flips isPresented = false shortly before delivering photoItems.
        lifecycle.showingPhotos = false
        _ = lifecycle.handlePickerDismissed(itemsAreEmpty: { true })
        try await Task.sleep(for: .milliseconds(15))

        var receivedDestination: Destination?
        var receivedGeneration: UUID?
        let prep = try XCTUnwrap(lifecycle.beginPreparation(count: 2) { dest, gen, didPrepareOne in
            receivedDestination = dest
            receivedGeneration = gen
            didPrepareOne()
            didPrepareOne()
        })
        await prep.value

        XCTAssertEqual(receivedDestination, target)
        XCTAssertEqual(receivedGeneration, expectedGeneration)
        XCTAssertEqual(lifecycle.preparedCount, 2)
        XCTAssertNil(lifecycle.destination)
        XCTAssertNil(lifecycle.generation)
    }

    @MainActor func testPhotosPickerFailedAuthorizationClearsCapturedTargetImmediately() async throws {
        let fixture = try PickerFixture(allowed: false); defer { fixture.clean() }
        try await fixture.installPlugin()
        let target = try await fixture.destination("Unauthorized photos target")
        await fixture.select(target)
        let model = fixture.model
        let lifecycle = PhotoSelectionLifecycle()

        let auth = try XCTUnwrap(lifecycle.beginSelection(model: model))
        await auth.value

        XCTAssertFalse(lifecycle.showingPhotos)
        XCTAssertTrue(model.showPro)
        XCTAssertNil(lifecycle.destination, "Failed preflight must clear photoDestination so later edits never emit a stale notice")
        XCTAssertNil(lifecycle.generation)
        var edited = target
        edited.revision = UUID()
        XCTAssertFalse(lifecycle.handleDestinationsChanged([edited], model: model))
        XCTAssertNil(model.uploadNotice)
    }

    @MainActor func testPrePickerAuthNeverExposesBottomPreparationDockOrDimsHeroDeck() {
        // Pre-picker authorization (file or photo) is not part of the bottom dock or hero dimming policy.
        XCTAssertFalse(UploadPreparationPresentation.shouldShowBottomDock(
            isPhotoPreparationVisible: false,
            isDropPreparationVisible: false,
            isDownloadingRemoteURL: false
        ))
        XCTAssertTrue(UploadPreparationPresentation.shouldShowBottomDock(
            isPhotoPreparationVisible: true,
            isDropPreparationVisible: false,
            isDownloadingRemoteURL: false
        ))
        XCTAssertTrue(UploadPreparationPresentation.shouldShowBottomDock(
            isPhotoPreparationVisible: false,
            isDropPreparationVisible: true,
            isDownloadingRemoteURL: false
        ))
        XCTAssertTrue(UploadPreparationPresentation.shouldShowBottomDock(
            isPhotoPreparationVisible: false,
            isDropPreparationVisible: false,
            isDownloadingRemoteURL: true
        ))
        XCTAssertFalse(UploadPreparationPresentation.shouldDimHeroDeck(
            targetIsReady: true,
            isPhotoPreparationVisible: false,
            isDropPreparationVisible: false
        ))
        XCTAssertTrue(UploadPreparationPresentation.shouldDimHeroDeck(
            targetIsReady: false,
            isPhotoPreparationVisible: false,
            isDropPreparationVisible: false
        ))
        XCTAssertFalse(UploadPreparationPresentation.shouldVisuallyDisableTargetPicker(
            isPhotoPreparationVisible: false,
            isDropPreparationVisible: false
        ))
        XCTAssertTrue(UploadPreparationPresentation.shouldVisuallyDisableTargetPicker(
            isPhotoPreparationVisible: true,
            isDropPreparationVisible: false
        ))
        XCTAssertTrue(UploadPreparationPresentation.shouldVisuallyDisableTargetPicker(
            isPhotoPreparationVisible: false,
            isDropPreparationVisible: true
        ))
        XCTAssertFalse(UploadPreparationPresentation.shouldVisuallyDisableMacSelectionControls(
            isPreparingFileSelection: true,
            showSlowAuthSpinner: false
        ))
        XCTAssertFalse(UploadPreparationPresentation.shouldVisuallyDisableMacSelectionControls(
            isPreparingFileSelection: false,
            showSlowAuthSpinner: true
        ))
        XCTAssertTrue(UploadPreparationPresentation.shouldVisuallyDisableMacSelectionControls(
            isPreparingFileSelection: true,
            showSlowAuthSpinner: true
        ))
        XCTAssertEqual(UploadPreparationPresentation.contentPreparationGraceDelay, .milliseconds(200))
        XCTAssertEqual(UploadPreparationPresentation.slowAuthSpinnerDelay, .milliseconds(350))
    }

    @MainActor func testCompletedJobRecordResolverAndCompactCompressionFormatting() throws {
        let target = Destination(name: "Cloudflare R2", pluginID: "app.upic.s3")
        let succeededID = UUID()
        let succeededJob = UploadJob(
            id: succeededID,
            destination: target,
            pluginVersion: "1.0.0",
            filename: "banner.png",
            stagedFileName: "banner.webp",
            objectKey: "banner.webp",
            state: .succeeded,
            resultURL: "https://cdn.example.invalid/banner.webp",
            uploadFilename: "banner.webp",
            originalByteCount: 2_400_000,
            uploadedByteCount: 186_000
        )

        // Fallback synthesizes an UploadRecord from succeeded job metadata when history record is absent.
        let fallback = try XCTUnwrap(UploadJobRecordResolver.resolvedRecord(for: succeededJob, in: []))
        XCTAssertEqual(fallback.id, succeededID)
        XCTAssertEqual(fallback.filename, "banner.png")
        XCTAssertEqual(fallback.url, "https://cdn.example.invalid/banner.webp")
        XCTAssertEqual(fallback.mimeType, "image/webp")
        XCTAssertEqual(fallback.originalByteCount, 2_400_000)
        XCTAssertEqual(fallback.uploadedByteCount, 186_000)
        XCTAssertEqual(fallback.byteCount, 186_000)

        // Matching live record in model.records takes precedence over fallback.
        let liveRecord = UploadRecord(
            id: succeededID,
            destinationID: target.id,
            destinationName: target.name,
            pluginID: target.pluginID,
            filename: "banner.png",
            mimeType: "image/webp",
            byteCount: 186_000,
            url: "https://cdn.example.invalid/banner.webp",
            thumbnailName: "thumb-banner.jpg",
            originalByteCount: 2_400_000,
            uploadedByteCount: 186_000
        )
        XCTAssertEqual(UploadJobRecordResolver.resolvedRecord(for: succeededJob, in: [liveRecord]), liveRecord)

        // Failed job without matching record does not open detail sheet.
        let failedJob = UploadJob(
            destination: target,
            pluginVersion: "1.0.0",
            filename: "broken.png",
            stagedFileName: "broken.png",
            objectKey: "broken.png",
            state: .failed,
            errorMessage: "Network failed"
        )
        XCTAssertNil(UploadJobRecordResolver.resolvedRecord(for: failedJob, in: []))

        // Compact compression formatting stays concise for narrow rows while matching full summary.
        let savings = try XCTUnwrap(CompressionSavingsFormatter.summary(for: succeededJob))
        XCTAssertEqual(savings.compactPercent, "-92%")
        XCTAssertEqual(savings.full, CompressionSavingsFormatter.format(for: succeededJob))
        XCTAssertTrue(savings.sizeTransition.contains("→"))
        XCTAssertNil(CompressionSavingsFormatter.summary(for: failedJob))
    }

    @MainActor func testPrepareContinuedUploadReceivesExactAdmittedDestinationBeforeRefresh() async throws {
        let fixture = try PickerFixture(); defer { fixture.clean() }
        try await fixture.installPlugin()
        let model = fixture.model
        let first = try await fixture.destination("First Target")
        let second = try await fixture.destination("Cloudflare R2")
        await fixture.select(first)
        XCTAssertEqual(model.destinations.first?.id, first.id)

        let file = fixture.directory.appendingPathComponent("diagram.txt")
        try Data("live activity destination test".utf8).write(to: file)

        var admittedNameDuringHook: String?
        var hookSawJobsCount: Int?
        model.prepareContinuedUpload = { [weak model] ids, _ in
            admittedNameDuringHook = model?.lastAdmittedDestination?.name
            hookSawJobsCount = model?.jobs.filter { ids.contains($0.id) }.count
        }

        let ids = await model.performUpload(
            [file],
            to: second,
            expectedGeneration: model.snapshotGeneration,
            checkEntitlements: false
        )
        XCTAssertEqual(ids.count, 1)
        XCTAssertEqual(admittedNameDuringHook, second.name,
                       "Continued upload & Live Activity hook must receive the actual admitted destination, not destinations.first")
        XCTAssertEqual(hookSawJobsCount, 0,
                       "prepareContinuedUpload runs synchronously before refresh() so lastAdmittedDestination is required")
        XCTAssertEqual(model.lastAdmittedDestination?.id, second.id)

        // Admission launches the synthetic plugin asynchronously. Keep this
        // temporary store alive until the worker has persisted its result.
        let id = try XCTUnwrap(ids.first)
        let generation = try XCTUnwrap(model.snapshotGeneration)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if try await model.store.job(id: id, expectedGeneration: generation)?.state.isTerminal == true { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The synthetic upload worker did not finish before fixture cleanup")
    }
}

@MainActor private struct PickerFixture {
    let directory: URL
    let model: AppModel
    let access: PickerAccess
    init(allowed: Bool = true, held: Bool = false) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicPicker-\(UUID())")
        access = PickerAccess(allowed: allowed, held: held)
        let access = access
        model = try AppModel(directory: directory, preparationAccessCheck: { await access.refresh() })
    }
    func clean() { try? FileManager.default.removeItem(at: directory) }
    func installPlugin(fields: [PluginField] = []) async throws {
        let source = directory.appendingPathComponent("synthetic-plugin")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "synthetic.plugin", name: "Picker fixture", allowedHosts: ["upload.example.invalid"], fields: fields)
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(ctx) { return {}; } function finishUpload(ctx) { return {}; }".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        _ = try await model.catalog.install(from: source, trust: true)
    }
    func destination(_ name: String, pluginID: String = "synthetic.plugin") async throws -> Destination {
        try await model.store.saveDestination(Destination(name: name, pluginID: pluginID), intent: .create,
            expectedGeneration: model.store.accountGeneration())
    }
    func select(_ destination: Destination) async {
        await model.refresh()
        model.selectedDestinationID = destination.id
    }
}

/// A controllable purchase/trial answer. It never calls StoreKit or writes trial state.
@MainActor private final class PickerAccess {
    let allowed: Bool
    let held: Bool
    private(set) var calls = 0
    private var pending: [CheckedContinuation<Bool, Never>] = []
    init(allowed: Bool, held: Bool) { self.allowed = allowed; self.held = held }
    func refresh() async -> Bool {
        calls += 1
        if held { return await withCheckedContinuation { pending.append($0) } }
        return allowed
    }
    func completeNext(_ allowed: Bool) {
        guard !pending.isEmpty else { XCTFail("No pending access request"); return }
        pending.removeFirst().resume(returning: allowed)
    }
    func waitForCalls(_ count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while calls < count && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(calls, count)
        guard calls == count else { throw NSError(domain: "PickerFixture", code: 1) }
    }
}
