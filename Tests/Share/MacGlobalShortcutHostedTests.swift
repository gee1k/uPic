#if os(macOS)
import AppKit
import Foundation
import KeyboardShortcuts
import XCTest
@testable import UPicUI

/// Opt-in acceptance driven by one external key press while Finder is frontmost.
/// The test's handlers only count events. They never call either upload action.
final class MacGlobalShortcutHostedTests: XCTestCase {
    @MainActor
    func testGlobalShortcutReachesInactiveHostExactlyOnce() async throws {
        continueAfterFailure = true
        let environment = ProcessInfo.processInfo.environment
        guard environment["UPIC_GLOBAL_SHORTCUT_ACCEPTANCE"] == "1" else {
            throw XCTSkip("Requires an explicitly coordinated external shortcut press.")
        }
        #if !DEBUG
        throw ShortcutAcceptanceFailure("The isolated app host requires a DEBUG configuration.")
        #else
        // The real app's shared shortcut controller disables global registration
        // for this test environment. Require a fresh, recognizable host library
        // as well as the separate preferences used by the counter controller.
        let prefix = "uPic-GlobalShortcut-"
        guard let storageName = environment["UPIC_TEST_STORAGE_NAME"],
              storageName.hasPrefix(prefix),
              UUID(uuidString: String(storageName.dropFirst(prefix.count))) != nil,
              environment["UPIC_TEST_DATA_DIR"] == nil else {
            throw ShortcutAcceptanceFailure("Set UPIC_TEST_STORAGE_NAME to uPic-GlobalShortcut-<new UUID>, without UPIC_TEST_DATA_DIR.")
        }

        let suite = "com.svend.uPic.global-shortcut-acceptance.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let initialLibraryEnabled = KeyboardShortcuts.isEnabled
        let originalStandardValue = UserDefaults.standard.data(forKey: MacKeyboardShortcuts.storageKey)
        let controller = MacKeyboardShortcuts(defaults: defaults, allowsGlobalRegistration: true)
        defer {
            controller.stop()
            defaults.removePersistentDomain(forName: suite)
            KeyboardShortcuts.isEnabled = initialLibraryEnabled
        }
        let evidence = try ShortcutEvidence()
        let counter = ShortcutCounter(evidence: evidence)
        var cleanlyStopped = false
        defer {
            if !cleanlyStopped {
                evidence.recordCleanupFallback(pasteCount: counter.pasteCount, screenshotCount: counter.screenshotCount)
            }
            let attachment = XCTAttachment(string: evidence.contents)
            attachment.name = "Global shortcut counter evidence"
            attachment.lifetime = .keepAlways
            add(attachment)
            evidence.close()
        }

        let shortcut = KeyboardShortcuts.Shortcut(.p, modifiers: [.control, .option, .command])
        guard !shortcut.isTakenBySystem else {
            throw ShortcutAcceptanceFailure("The temporary Control-Option-Command-P shortcut is assigned to a system action; no listener was started.")
        }
        guard controller.setShortcut(nil, for: .screenshot),
              controller.setShortcut(shortcut, for: .paste) else {
            throw ShortcutAcceptanceFailure("The isolated shortcut configuration was rejected.")
        }
        controller.start(paste: { counter.receive(.paste) }, screenshot: { counter.receive(.screenshot) })

        // The library exposes no registration-result API for a raw shortcut.
        // Allow its listener Task to run, then announce only that we are waiting.
        // A received event, not this marker, is the registration/delivery proof.
        try await Task.sleep(for: .milliseconds(200))
        try evidence.record("waiting", fields: [
            "shortcut": "Control-Option-Command-P", "timeoutSeconds": 90,
            "libraryEnabled": KeyboardShortcuts.isEnabled, "hostIsActive": NSApp.isActive,
            "expectedForegroundBundleID": "com.apple.finder",
            "registrationConfirmed": false, "evidencePath": evidence.url.path
        ])
        let deadline = ContinuousClock.now.advanced(by: .seconds(90))
        while counter.pasteCount == 0 && counter.screenshotCount == 0 && counter.evidenceFailure == nil {
            guard ContinuousClock.now < deadline else {
                try evidence.record("timeout", fields: ["pasteCount": counter.pasteCount, "screenshotCount": counter.screenshotCount,
                    "libraryEnabled": KeyboardShortcuts.isEnabled, "hostIsActive": NSApp.isActive])
                throw ShortcutAcceptanceFailure("No external shortcut event arrived within 90 seconds. This does not distinguish an occupied shortcut from an injection path that bypasses Carbon.")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        if let failure = counter.evidenceFailure { throw failure }

        // Observe a short settling interval so one physical press cannot pass
        // while two independent delivery paths invoke the same handler.
        try await Task.sleep(for: .milliseconds(750))
        if let failure = counter.evidenceFailure { throw failure }
        XCTAssertEqual(counter.pasteCount, 1, "One external press must invoke the action exactly once.")
        XCTAssertEqual(counter.screenshotCount, 0, "The unassigned action must remain inactive.")
        let delivery = try XCTUnwrap(counter.firstPaste)
        XCTAssertFalse(delivery.hostWasActive, "This must exercise the global path while the host is inactive.")
        XCTAssertEqual(delivery.foregroundBundleID, "com.apple.finder")

        controller.stop()
        // Stream termination schedules removal on MainActor. Keep the event
        // loop available for that cleanup before restoring its initial state.
        try await Task.sleep(for: .milliseconds(200))
        defaults.removePersistentDomain(forName: suite)
        KeyboardShortcuts.isEnabled = initialLibraryEnabled
        XCTAssertEqual(counter.pasteCount, 1)
        XCTAssertEqual(counter.screenshotCount, 0)
        XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        XCTAssertEqual(UserDefaults.standard.data(forKey: MacKeyboardShortcuts.storageKey), originalStandardValue)
        try evidence.record("stopped", fields: [
            "pasteCount": counter.pasteCount, "screenshotCount": counter.screenshotCount,
            "isolatedPreferencesRemoved": defaults.persistentDomain(forName: suite)?.isEmpty ?? true,
            "libraryEnabledRestored": KeyboardShortcuts.isEnabled == initialLibraryEnabled
        ])
        cleanlyStopped = true
        #endif
    }
}

@MainActor private final class ShortcutCounter {
    struct Delivery {
        let hostWasActive: Bool
        let foregroundBundleID: String?
    }
    private let evidence: ShortcutEvidence
    private(set) var pasteCount = 0
    private(set) var screenshotCount = 0
    private(set) var firstPaste: Delivery?
    private(set) var evidenceFailure: Error?

    init(evidence: ShortcutEvidence) { self.evidence = evidence }

    func receive(_ action: MacUploadShortcut) {
        let delivery = Delivery(hostWasActive: NSApp.isActive,
                                foregroundBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        switch action {
        case .paste:
            pasteCount += 1
            if firstPaste == nil { firstPaste = delivery }
        case .screenshot:
            screenshotCount += 1
        }
        do {
            try evidence.record("triggered", fields: [
                "action": action.rawValue, "pasteCount": pasteCount, "screenshotCount": screenshotCount,
                "hostWasActive": delivery.hostWasActive,
                "foregroundBundleID": delivery.foregroundBundleID ?? "unavailable"
            ])
        } catch { evidenceFailure = error }
    }
}

@MainActor private final class ShortcutEvidence {
    let url: URL
    private let handle: FileHandle
    private(set) var contents = ""

    init() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("uPic-GlobalShortcut-Evidence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        url = directory.appendingPathComponent("events.jsonl")
        try Data().write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
    }

    func record(_ event: String, fields: [String: Any] = [:]) throws {
        var entry = fields
        entry["event"] = event
        entry["timestamp"] = Date().ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))
        let data = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) + Data([0x0A])
        contents += String(decoding: data, as: UTF8.self)
        try handle.write(contentsOf: data)
        FileHandle.standardError.write(data)
    }

    func recordCleanupFallback(pasteCount: Int, screenshotCount: Int) {
        do {
            try record("cleanup-after-failure", fields: ["pasteCount": pasteCount, "screenshotCount": screenshotCount])
        } catch {
            contents += "Evidence write failed during cleanup: \(error.localizedDescription)\n"
        }
    }

    func close() { try? handle.close() }
}

private struct ShortcutAcceptanceFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
#endif
