#if os(macOS)
import AppKit
import KeyboardShortcuts
import XCTest
@testable import UPicUI

final class MacKeyboardShortcutsTests: XCTestCase {
    @MainActor func testScreenshotDefaultAndMigrationPreserveCustomPasteAndReserveSaveAs() throws {
        let suite = "uPic-shortcut-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saveAs = KeyboardShortcuts.Shortcut(.s, modifiers: [.command, .shift])
        let screenshot = KeyboardShortcuts.Shortcut(.s, modifiers: [.command, .control])
        let fresh = MacKeyboardShortcuts(defaults: defaults, allowsGlobalRegistration: false)
        XCTAssertEqual(fresh.shortcut(for: .screenshot), screenshot)
        XCTAssertFalse(fresh.setShortcut(saveAs, for: .screenshot))
        XCTAssertFalse(fresh.setShortcut(saveAs, for: .paste))

        for paste in [KeyboardShortcuts.Shortcut(.u, modifiers: [.command, .shift]), screenshot] {
            let stored = try JSONEncoder().encode(["paste": paste, "screenshot": saveAs])
            defaults.set(stored, forKey: MacKeyboardShortcuts.storageKey)
            let migrated = MacKeyboardShortcuts(defaults: defaults, allowsGlobalRegistration: false)
            XCTAssertEqual(migrated.shortcut(for: .paste), paste)
            XCTAssertEqual(migrated.shortcut(for: .screenshot), paste == screenshot ? nil : screenshot)
        }
    }

    @MainActor func testClearedValuesSurviveRelaunchAndRemoveMenuEquivalent() throws {
        let suite = "uPic-shortcut-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcuts = MacKeyboardShortcuts(defaults: defaults, allowsGlobalRegistration: false)
        XCTAssertNotNil(shortcuts.shortcut(for: .paste))
        XCTAssertTrue(shortcuts.setShortcut(nil, for: .paste))
        XCTAssertTrue(shortcuts.setShortcut(nil, for: .screenshot))

        let reloaded = MacKeyboardShortcuts(defaults: defaults, allowsGlobalRegistration: false)
        XCTAssertNil(reloaded.shortcut(for: .paste))
        XCTAssertNil(reloaded.shortcut(for: .screenshot))
        XCTAssertNil(reloaded.displayText(for: .paste))
        XCTAssertNil(reloaded.swiftUIShortcut(for: .paste))
        let item = NSMenuItem(title: "Paste", action: nil, keyEquivalent: "u")
        item.keyEquivalentModifierMask = [.command, .shift]
        reloaded.apply(to: item, for: .paste)
        XCTAssertEqual(item.keyEquivalent, "")
        XCTAssertEqual(item.keyEquivalentModifierMask, [])

        reloaded.restoreDefaults()
        XCTAssertTrue(reloaded.usesDefaults)
        let restored = MacKeyboardShortcuts(defaults: defaults, allowsGlobalRegistration: false)
        XCTAssertTrue(restored.usesDefaults)
        restored.apply(to: item, for: .paste)
        XCTAssertEqual(item.keyEquivalent, "u")
        XCTAssertEqual(item.keyEquivalentModifierMask, [.command, .shift])
    }

    @MainActor func testEditingCommandsAndDuplicateAssignmentsAreRejected() throws {
        let suite = "uPic-shortcut-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcuts = MacKeyboardShortcuts(defaults: defaults, allowsGlobalRegistration: false)
        let original = shortcuts.shortcut(for: .paste)
        for key: KeyboardShortcuts.Key in [.a, .c, .v, .x, .z] {
            XCTAssertFalse(shortcuts.setShortcut(.init(key, modifiers: .command), for: .paste))
            XCTAssertEqual(shortcuts.shortcut(for: .paste), original)
        }
        XCTAssertFalse(shortcuts.setShortcut(.init(.z, modifiers: [.command, .shift]), for: .paste))
        XCTAssertFalse(shortcuts.setShortcut(.init(.v, modifiers: [.command, .option, .shift]), for: .paste))
        XCTAssertFalse(shortcuts.setShortcut(try XCTUnwrap(shortcuts.shortcut(for: .screenshot)), for: .paste))

        let custom = KeyboardShortcuts.Shortcut(.p, modifiers: [.control, .command])
        XCTAssertTrue(shortcuts.setShortcut(custom, for: .paste))
        XCTAssertFalse(shortcuts.setShortcut(custom, for: .screenshot))
        XCTAssertTrue(shortcuts.setShortcut(nil, for: .paste))
        XCTAssertTrue(shortcuts.setShortcut(custom, for: .screenshot))
        let reloaded = MacKeyboardShortcuts(defaults: defaults, allowsGlobalRegistration: false)
        XCTAssertNil(reloaded.shortcut(for: .paste))
        XCTAssertEqual(reloaded.shortcut(for: .screenshot), custom)
    }

    @MainActor func testUnreadableOrUnsafeStoredValuesDoNotReactivateDefaults() throws {
        let suite = "uPic-shortcut-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("not-json".utf8), forKey: MacKeyboardShortcuts.storageKey)
        let corrupt = MacKeyboardShortcuts(defaults: defaults, allowsGlobalRegistration: false)
        XCTAssertNil(corrupt.shortcut(for: .paste))
        XCTAssertNil(corrupt.shortcut(for: .screenshot))

        struct StoredValues: Encodable {
            let paste: KeyboardShortcuts.Shortcut
            let screenshot: KeyboardShortcuts.Shortcut
        }
        let unsafe = StoredValues(paste: .init(.v, modifiers: .command), screenshot: .init(.x, modifiers: .command))
        defaults.set(try JSONEncoder().encode(unsafe), forKey: MacKeyboardShortcuts.storageKey)
        let protected = MacKeyboardShortcuts(defaults: defaults, allowsGlobalRegistration: false)
        XCTAssertNil(protected.shortcut(for: .paste))
        XCTAssertNil(protected.shortcut(for: .screenshot))

        let duplicate = StoredValues(paste: .init(.p, modifiers: [.control, .command]), screenshot: .init(.p, modifiers: [.control, .command]))
        defaults.set(try JSONEncoder().encode(duplicate), forKey: MacKeyboardShortcuts.storageKey)
        let disambiguated = MacKeyboardShortcuts(defaults: defaults, allowsGlobalRegistration: false)
        XCTAssertNil(disambiguated.shortcut(for: .paste))
        XCTAssertNil(disambiguated.shortcut(for: .screenshot))
    }

    @MainActor func testSeparateSuitesCannotChangeEachOthersAssignments() throws {
        let firstSuite = "uPic-shortcut-tests-\(UUID().uuidString)"
        let secondSuite = "uPic-shortcut-tests-\(UUID().uuidString)"
        let firstDefaults = try XCTUnwrap(UserDefaults(suiteName: firstSuite))
        let secondDefaults = try XCTUnwrap(UserDefaults(suiteName: secondSuite))
        defer {
            firstDefaults.removePersistentDomain(forName: firstSuite)
            secondDefaults.removePersistentDomain(forName: secondSuite)
        }
        let first = MacKeyboardShortcuts(defaults: firstDefaults, allowsGlobalRegistration: false)
        let second = MacKeyboardShortcuts(defaults: secondDefaults, allowsGlobalRegistration: false)
        XCTAssertTrue(first.setShortcut(nil, for: .paste))
        XCTAssertTrue(second.usesDefaults)
        let firstReloaded = MacKeyboardShortcuts(defaults: firstDefaults, allowsGlobalRegistration: false)
        XCTAssertNil(firstReloaded.shortcut(for: .paste))
        XCTAssertNotNil(second.shortcut(for: .paste))
    }
}
#endif
