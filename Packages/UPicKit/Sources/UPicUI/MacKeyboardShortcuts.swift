import UPicLocalization
#if os(macOS)
import AppKit
import CryptoKit
import KeyboardShortcuts
import Observation
import SwiftUI

public enum MacUploadShortcut: String, CaseIterable, Sendable {
    case paste, screenshot

    var title: String {
        switch self {
        case .paste: L10n.tr("粘贴并上传")
        case .screenshot: L10n.tr("截图并上传")
        }
    }
}

/// A single recorded value drives the recorder, global listener, and menu item.
/// KeyboardShortcuts' binding API allows isolated test preferences without
/// changing UserDefaults.standard or registering the real app's global keys.
@MainActor @Observable public final class MacKeyboardShortcuts {
    public static let shared: MacKeyboardShortcuts = {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let identifier = environment["UPIC_TEST_STORAGE_NAME"] ?? environment["UPIC_TEST_DATA_DIR"] {
            let suffix = SHA256.hash(data: Data(identifier.utf8)).map { String(format: "%02x", $0) }.joined()
            guard let defaults = UserDefaults(suiteName: "com.svend.uPic.shortcut-tests." + suffix) else {
                preconditionFailure("Cannot create isolated shortcut preferences.")
            }
            return MacKeyboardShortcuts(defaults: defaults, allowsGlobalRegistration: false)
        }
        #endif
        return MacKeyboardShortcuts(defaults: .standard, allowsGlobalRegistration: true)
    }()

    private struct Configuration: Codable, Equatable {
        var paste: KeyboardShortcuts.Shortcut?
        var screenshot: KeyboardShortcuts.Shortcut?

        subscript(action: MacUploadShortcut) -> KeyboardShortcuts.Shortcut? {
            get { action == .paste ? paste : screenshot }
            set {
                switch action {
                case .paste: paste = newValue
                case .screenshot: screenshot = newValue
                }
            }
        }
        static let initial = Self(paste: .init(.u, modifiers: [.command, .shift]),
                                  screenshot: .init(.s, modifiers: [.command, .control]))
    }

    static let storageKey = "uPic.globalShortcuts.v1"
    private var configuration: Configuration
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let allowsGlobalRegistration: Bool
    @ObservationIgnored private var handlers: [MacUploadShortcut: @MainActor () -> Void] = [:]
    @ObservationIgnored private var listeners: [MacUploadShortcut: Task<Void, Never>] = [:]
    @ObservationIgnored private var menuObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var trackingMenus: Set<ObjectIdentifier> = []

    init(defaults: UserDefaults, allowsGlobalRegistration: Bool) {
        self.defaults = defaults
        self.allowsGlobalRegistration = allowsGlobalRegistration
        if defaults.object(forKey: Self.storageKey) == nil {
            configuration = .initial
        } else {
            // Existing but unreadable settings must not reactivate old defaults.
            configuration = defaults.data(forKey: Self.storageKey)
                .flatMap { try? JSONDecoder().decode(Configuration.self, from: $0) }
                ?? Configuration()
        }
        // Defaults were persisted even when the user never opened Settings.
        if configuration.screenshot == .init(.s, modifiers: [.command, .shift]) {
            let replacement = Configuration.initial.screenshot
            configuration.screenshot = configuration.paste == replacement ? nil : replacement
        }
        for action in MacUploadShortcut.allCases {
            if let shortcut = configuration[action], Self.isReservedForEditing(shortcut) {
                configuration[action] = nil
            }
        }
        if let paste = configuration.paste, paste == configuration.screenshot {
            configuration = Configuration()
        }
        persist()
    }

    public func displayText(for action: MacUploadShortcut) -> String? { configuration[action]?.description }
    public func swiftUIShortcut(for action: MacUploadShortcut) -> SwiftUI.KeyboardShortcut? { configuration[action]?.toSwiftUI }
    public func apply(to item: NSMenuItem, for action: MacUploadShortcut) { item.setShortcut(configuration[action]) }

    func shortcut(for action: MacUploadShortcut) -> KeyboardShortcuts.Shortcut? { configuration[action] }
    var usesDefaults: Bool { configuration == .initial }
    var defaultDescription: String { Configuration.initial.paste!.description + L10n.tr("、") + Configuration.initial.screenshot!.description }

    func binding(for action: MacUploadShortcut) -> Binding<KeyboardShortcuts.Shortcut?> {
        Binding(get: { self.shortcut(for: action) }, set: { _ = self.setShortcut($0, for: action) })
    }

    func validation(_ shortcut: KeyboardShortcuts.Shortcut, for action: MacUploadShortcut) -> KeyboardShortcuts.ValidationResult {
        if Self.isReservedForEditing(shortcut) {
            return .disallow(reason: L10n.tr("此快捷键用于文本编辑，请选择其他组合键。"))
        }
        if let other = MacUploadShortcut.allCases.first(where: { $0 != action && configuration[$0] == shortcut }) {
            return .disallow(reason: L10n.tr("此快捷键已用于“\(other.title)”，请另选一个。"))
        }
        return .allow
    }

    @discardableResult
    func setShortcut(_ shortcut: KeyboardShortcuts.Shortcut?, for action: MacUploadShortcut) -> Bool {
        if let shortcut, case .disallow = validation(shortcut, for: action) { return false }
        guard configuration[action] != shortcut else { return true }
        configuration[action] = shortcut
        persist()
        refreshListeners()
        return true
    }

    func restoreDefaults() {
        configuration = .initial
        persist()
        refreshListeners()
    }

    public func start(paste: @escaping @MainActor () -> Void, screenshot: @escaping @MainActor () -> Void) {
        stop()
        guard allowsGlobalRegistration else { return }
        handlers = [.paste: paste, .screenshot: screenshot]
        let center = NotificationCenter.default
        menuObservers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] notification in
                guard let menu = notification.object as? NSMenu else { return }
                let identifier = ObjectIdentifier(menu)
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.trackingMenus.insert(identifier)
                    KeyboardShortcuts.isEnabled = false
                }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] notification in
                guard let menu = notification.object as? NSMenu else { return }
                let identifier = ObjectIdentifier(menu)
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.trackingMenus.remove(identifier)
                    KeyboardShortcuts.isEnabled = self.trackingMenus.isEmpty
                }
            }
        ]
        // The library recommends disabling global delivery while NSMenu tracks;
        // the native menu then handles its displayed equivalent exactly once.
        KeyboardShortcuts.isEnabled = true
        refreshListeners()
    }

    public func stop() {
        for listener in listeners.values { listener.cancel() }
        listeners.removeAll()
        handlers.removeAll()
        for observer in menuObservers { NotificationCenter.default.removeObserver(observer) }
        menuObservers.removeAll()
        trackingMenus.removeAll()
        if allowsGlobalRegistration { KeyboardShortcuts.isEnabled = false }
    }

    private func refreshListeners() {
        for listener in listeners.values { listener.cancel() }
        listeners.removeAll()
        guard allowsGlobalRegistration else { return }
        for action in MacUploadShortcut.allCases {
            guard let shortcut = configuration[action], let handler = handlers[action] else { continue }
            listeners[action] = Task { [weak self] in
                for await event in KeyboardShortcuts.events(for: shortcut) where event == .keyUp {
                    guard !Task.isCancelled, let self, self.configuration[action] == shortcut else { return }
                    handler()
                }
            }
        }
    }

    private func persist() {
        // Codable nil is stored inside an existing record. It is distinct from
        // a first launch with no record, so clearing survives the next launch.
        guard let data = try? JSONEncoder().encode(configuration) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    private static func isReservedForEditing(_ shortcut: KeyboardShortcuts.Shortcut) -> Bool {
        let modifiers = shortcut.modifiers.intersection([.command, .option, .control, .shift])
        if modifiers == .command, let key = shortcut.key, [.a, .c, .v, .x, .z].contains(key) { return true }
        if modifiers == [.command, .shift], shortcut.key == .z || shortcut.key == .s { return true }
        return modifiers == [.command, .option, .shift] && shortcut.key == .v
    }
}

struct MacShortcutRecorder: View {
    let action: MacUploadShortcut
    private let shortcuts = MacKeyboardShortcuts.shared

    var body: some View {
        KeyboardShortcuts.Recorder(shortcut: shortcuts.binding(for: action))
            .shortcutValidation { shortcuts.validation($0, for: action) }
            .keyboardShortcutsConflictPolicy(.init(menuItem: .block, systemShortcut: .warn, disallowed: .block))
            .frame(width: 140, alignment: .trailing)
            .accessibilityLabel(L10n.tr("\(action.title)快捷键"))
            .accessibilityIdentifier("shortcut.recorder." + action.rawValue)
            .accessibilityAction(named: Text(L10n.tr("清空快捷键"))) {
                shortcuts.setShortcut(nil, for: action)
            }
    }
}
#endif
