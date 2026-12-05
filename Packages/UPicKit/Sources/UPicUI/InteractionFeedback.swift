import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Unified Cross-Platform Interaction Tokens

public enum UPicInteractionPlatform: String, Sendable, Hashable, CaseIterable {
    case iOS
    case macOS
}

/// Semantic interactive surface roles shared across iOS, iPadOS, and macOS.
public enum UPicInteractionSurfaceKind: String, Sendable, Hashable, CaseIterable {
    /// Flagship gradient hero cards and prominent primary CTAs.
    case primaryHero
    /// Secondary opaque surface cards and action tiles.
    case surfaceTile
    /// Full-width horizontal action bars and secondary banners.
    case surfaceBar
    /// Photographic thumbnails and media preview surfaces.
    case media
    /// Compact capsules, chips, quick-insert tokens, and inline icon buttons.
    case compactPill
    /// Custom list rows, sidebar rows, and multi-button rows (no scale per Apple HIG).
    case listRow
    /// iOS Form button/menu rows (zero layout expansion, crisp cell-style fill, no scale).
    case formRow
}

/// Exact clipping/overlay contour for tactile scrims, borders, and pointer effects.
public enum UPicInteractionShape: Sendable, Hashable {
    case roundedRectangle(CGFloat)
    case capsule
    case circle

    public var anyShape: AnyShape {
        switch self {
        case .roundedRectangle(let radius):
            AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        case .capsule:
            AnyShape(Capsule(style: .continuous))
        case .circle:
            AnyShape(Circle())
        }
    }
}

/// Deterministic black/white translucent tone so Light/Dark contrast direction
/// and alpha steps remain unit-testable across platforms.
public struct UPicInteractionTone: Sendable, Hashable {
    public enum Base: String, Sendable, Hashable {
        case black
        case white
    }

    public let base: Base
    public let opacity: Double

    public init(base: Base, opacity: Double) {
        self.base = base
        self.opacity = opacity
    }

    public static func black(_ opacity: Double) -> Self {
        Self(base: .black, opacity: opacity)
    }

    public static func white(_ opacity: Double) -> Self {
        Self(base: .white, opacity: opacity)
    }

    public var color: Color {
        switch base {
        case .black: Color.black.opacity(opacity)
        case .white: Color.white.opacity(opacity)
        }
    }
}

/// Cross-platform representation of iPadOS pointer hover behavior.
public enum UPicIOSHoverEffectKind: String, Sendable, Hashable, CaseIterable {
    case lift
    case highlight
}

/// Single source of truth for uPic's tactile visual, timing, and motion tokens.
/// Never relies on view-wide `.opacity(0.92)` attenuation on opaque cards;
/// every surface uses clipped adaptive scrims that darken in Light Mode and
/// illuminate opaque surfaces in Dark Mode per Apple HIG.
public enum UPicInteractionTokens {
    // MARK: Default Radii & Accent
    public static let iosCardRadius: CGFloat = 22
    public static let iosTileRadius: CGFloat = 18
    public static let iosMediaRadius: CGFloat = 16
    public static let iosRowRadius: CGFloat = 12
    public static let iosFormRowRadius: CGFloat = 10

    public static let macCardRadius: CGFloat = 12
    public static let macTileRadius: CGFloat = 10
    public static let macControlRadius: CGFloat = 10
    public static let macMediaRadius: CGFloat = 10
    public static let macRowRadius: CGFloat = 8

    /// Matches `UPicTheme.brandAzure` (`#0A7DFF`) for cross-module public defaults.
    public static let defaultHoverTint = Color(red: 0.04, green: 0.49, blue: 1.0)

    // MARK: Asymmetric Timing
    public static let iosPressInDuration: TimeInterval = 0.04
    public static let iosScrimReleaseDuration: TimeInterval = 0.18
    public static let iosReleaseDuration: TimeInterval = 0.20
    public static let iosReleaseExtraBounce: Double = 0.04

    public static let macPressInDuration: TimeInterval = 0.035
    public static let macReleaseDuration: TimeInterval = 0.13
    public static let macHoverDuration: TimeInterval = 0.12

    // MARK: macOS Specialized Scales & Border Opacities
    public static let macPillPressedScale: CGFloat = 0.97
    public static let macMenuPressedScale: CGFloat = 0.99
    public static let macHoverBorderOpacity: Double = 0.42
    public static let macPressBorderOpacity: Double = 0.65

    // MARK: Primary Hero Rim & Surface Border Reinforcement
    public static let primaryHeroPressedRimBoost: UPicInteractionTone = .white(0.24)
    public static let primaryHeroMacHoverRim: UPicInteractionTone = .white(0.42)
    public static let primaryHeroMacPressRim: UPicInteractionTone = .white(0.50)

    public static func defaultShape(
        for kind: UPicInteractionSurfaceKind,
        platform: UPicInteractionPlatform
    ) -> UPicInteractionShape {
        switch (kind, platform) {
        case (.primaryHero, .iOS): .roundedRectangle(iosCardRadius)
        case (.surfaceTile, .iOS): .roundedRectangle(iosTileRadius)
        case (.surfaceBar, .iOS): .roundedRectangle(iosTileRadius)
        case (.media, .iOS): .roundedRectangle(iosMediaRadius)
        case (.compactPill, .iOS): .capsule
        case (.listRow, .iOS): .roundedRectangle(iosRowRadius)
        case (.formRow, .iOS): .roundedRectangle(iosFormRowRadius)

        case (.primaryHero, .macOS): .roundedRectangle(macCardRadius)
        case (.surfaceTile, .macOS): .roundedRectangle(macTileRadius)
        case (.surfaceBar, .macOS): .roundedRectangle(macControlRadius)
        case (.media, .macOS): .roundedRectangle(macMediaRadius)
        case (.compactPill, .macOS): .capsule
        case (.listRow, .macOS): .roundedRectangle(macRowRadius)
        case (.formRow, .macOS): .roundedRectangle(macRowRadius)
        }
    }

    public static func defaultCornerRadius(
        for kind: UPicInteractionSurfaceKind,
        platform: UPicInteractionPlatform
    ) -> CGFloat {
        switch defaultShape(for: kind, platform: platform) {
        case .roundedRectangle(let radius): radius
        case .capsule, .circle: 999
        }
    }

    public static func iosPulseFloorMilliseconds(for kind: UPicInteractionSurfaceKind) -> Int {
        switch kind {
        case .compactPill: 80
        case .primaryHero, .surfaceTile, .surfaceBar, .media, .listRow, .formRow: 90
        }
    }

    public static func iosPulseFloor(for kind: UPicInteractionSurfaceKind) -> Duration {
        .milliseconds(iosPulseFloorMilliseconds(for: kind))
    }

    public static func pressedScale(
        for kind: UPicInteractionSurfaceKind,
        platform: UPicInteractionPlatform,
        reduceMotion: Bool = false
    ) -> CGFloat {
        guard !reduceMotion else { return 1.0 }
        switch (kind, platform) {
        case (.primaryHero, .iOS): return 0.965
        case (.surfaceTile, .iOS): return 0.965
        case (.surfaceBar, .iOS): return 0.975
        case (.media, .iOS): return 0.98
        case (.compactPill, .iOS): return 0.94
        case (.listRow, .iOS), (.formRow, .iOS): return 1.0

        case (.primaryHero, .macOS): return 0.985
        case (.surfaceTile, .macOS): return 0.988
        case (.surfaceBar, .macOS): return 0.992
        case (.media, .macOS): return 0.99
        case (.compactPill, .macOS): return 0.96
        case (.listRow, .macOS), (.formRow, .macOS): return 1.0
        }
    }

    public static func scale(
        for kind: UPicInteractionSurfaceKind,
        platform: UPicInteractionPlatform,
        isPressed: Bool,
        reduceMotion: Bool
    ) -> CGFloat {
        guard isPressed, !reduceMotion else { return 1.0 }
        return pressedScale(for: kind, platform: platform, reduceMotion: false)
    }

    public static func macPillScale(isPressed: Bool, reduceMotion: Bool) -> CGFloat {
        guard isPressed, !reduceMotion else { return 1.0 }
        return macPillPressedScale
    }

    public static func macMenuScale(isPressed: Bool, reduceMotion: Bool) -> CGFloat {
        guard isPressed, !reduceMotion else { return 1.0 }
        return macMenuPressedScale
    }

    /// Clipped adaptive press scrim for each surface kind and color scheme.
    public static func pressScrim(
        for kind: UPicInteractionSurfaceKind,
        colorScheme: ColorScheme
    ) -> UPicInteractionTone {
        switch (kind, colorScheme) {
        case (.primaryHero, .light): .black(0.13)
        case (.primaryHero, .dark): .black(0.18)

        case (.surfaceTile, .light), (.surfaceBar, .light): .black(0.085)
        case (.surfaceTile, .dark), (.surfaceBar, .dark): .white(0.095)

        case (.media, .light), (.media, .dark): .black(0.16)

        case (.compactPill, .light): .black(0.10)
        case (.compactPill, .dark): .white(0.14)

        case (.listRow, .light), (.formRow, .light): .black(0.065)
        case (.listRow, .dark), (.formRow, .dark): .white(0.085)

        @unknown default: .black(0.085)
        }
    }

    /// Subtle hairline border reinforcement applied to opaque tiles/bars on press.
    public static func surfacePressedBorderReinforcement(
        for colorScheme: ColorScheme
    ) -> UPicInteractionTone {
        colorScheme == .dark ? .white(0.10) : .black(0.08)
    }

    /// Subtle hover overlay sheen for macOS interactive cards/media.
    public static func macCardHoverFill(
        for kind: UPicInteractionSurfaceKind,
        colorScheme: ColorScheme
    ) -> UPicInteractionTone {
        switch kind {
        case .primaryHero:
            .white(0.08)
        case .media:
            .white(0.05)
        case .surfaceTile, .surfaceBar, .compactPill, .listRow, .formRow:
            colorScheme == .dark ? .white(0.035) : .black(0.02)
        }
    }

    public static func macRowHoverFill(for colorScheme: ColorScheme) -> UPicInteractionTone {
        colorScheme == .dark ? .white(0.065) : .black(0.045)
    }

    public static func macRowPressFill(for colorScheme: ColorScheme) -> UPicInteractionTone {
        colorScheme == .dark ? .white(0.13) : .black(0.10)
    }

    public static func macPillHoverFill(for colorScheme: ColorScheme) -> UPicInteractionTone {
        colorScheme == .dark ? .white(0.07) : .black(0.05)
    }

    public static func macIconHoverFill(for colorScheme: ColorScheme) -> UPicInteractionTone {
        colorScheme == .dark ? .white(0.075) : .black(0.05)
    }

    public static func macIconPressFill(for colorScheme: ColorScheme) -> UPicInteractionTone {
        colorScheme == .dark ? .white(0.14) : .black(0.11)
    }

    public static func macElevatedIconHoverFill(for colorScheme: ColorScheme) -> UPicInteractionTone {
        colorScheme == .dark ? .white(0.12) : .white(0.16)
    }

    public static func macElevatedIconPressFill(for colorScheme: ColorScheme) -> UPicInteractionTone {
        colorScheme == .dark ? .white(0.18) : .black(0.14)
    }

    public static func macMenuHoverFill(for colorScheme: ColorScheme) -> UPicInteractionTone {
        colorScheme == .dark ? .white(0.04) : .black(0.025)
    }

    public static func macMenuPressFill(for colorScheme: ColorScheme) -> UPicInteractionTone {
        colorScheme == .dark ? .white(0.10) : .black(0.085)
    }

    public static func macSelectedRowFillOpacity(
        for colorScheme: ColorScheme,
        isHovered: Bool,
        isPressed: Bool
    ) -> Double {
        if isPressed { return colorScheme == .dark ? 0.28 : 0.22 }
        if isHovered { return colorScheme == .dark ? 0.24 : 0.18 }
        return colorScheme == .dark ? 0.20 : 0.14
    }

    public static func macSelectedRowBorderOpacity(
        isHovered: Bool,
        isPressed: Bool
    ) -> Double {
        if isPressed { return 0.48 }
        if isHovered { return 0.40 }
        return 0.32
    }

    public static func iosHoverEffectKind(
        for kind: UPicInteractionSurfaceKind
    ) -> UPicIOSHoverEffectKind {
        switch kind {
        case .primaryHero, .surfaceTile, .surfaceBar, .media:
            .lift
        case .compactPill, .listRow, .formRow:
            .highlight
        }
    }
}

// MARK: - Deterministic Highlight & Pointer State Engines

/// Pure state machine driving the dual-trigger iOS press pulse engine:
/// - Tracks live press-and-hold (`isHeld`) while enabled.
/// - Guarantees at least `pulseFloor` of visible press highlight on fast taps
///   (even inside `UIScrollView` where `delaysContentTouches` coalesces `isPressed`).
/// - Avoids lingering after a long press-and-hold that already satisfied `pulseFloor`.
/// - Lets an already-triggered pulse finish even if the button immediately disables itself.
public struct UPicPressHighlightState: Sendable, Equatable {
    public struct PulseSchedule: Sendable, Equatable {
        public let generation: UInt64
        public let duration: Duration

        public init(generation: UInt64, duration: Duration) {
            self.generation = generation
            self.duration = duration
        }
    }

    /// Maximum gap between SwiftUI setting `isPressed = false` and invoking the
    /// button action on finger lift from a sustained hold.
    public static let holdToTriggerGraceWindow: Duration = .milliseconds(32)

    public private(set) var isHeld = false
    public private(set) var isPulsing = false
    public private(set) var pulseGeneration: UInt64 = 0
    public private(set) var hapticRevision: UInt64 = 0

    private var holdStartedAt: ContinuousClock.Instant?
    private var lastHoldDuration: Duration?
    private var lastHoldEndedAt: ContinuousClock.Instant?

    public init() {}

    /// Active visual highlight combines live hold (gated on `isEnabled`) with an
    /// already-triggered tap pulse so self-disabling buttons still complete their
    /// crisp 80–90ms visual acknowledgment.
    public func isHighlighted(isEnabled: Bool) -> Bool {
        (isEnabled && isHeld) || isPulsing
    }

    public mutating func setHeld(
        _ held: Bool,
        isEnabled: Bool,
        now: ContinuousClock.Instant = .now
    ) {
        let effectiveHeld = isEnabled && held
        if effectiveHeld {
            if !isHeld {
                holdStartedAt = now
                lastHoldDuration = nil
                lastHoldEndedAt = nil
            }
            isHeld = true
        } else {
            if isHeld, let startedAt = holdStartedAt {
                let elapsed = startedAt.duration(to: now)
                lastHoldDuration = elapsed > .zero ? elapsed : .zero
                lastHoldEndedAt = now
            }
            holdStartedAt = nil
            isHeld = false
        }
    }

    public mutating func handleEnabledChange(_ isEnabled: Bool) {
        if !isEnabled {
            isHeld = false
            holdStartedAt = nil
            lastHoldDuration = nil
            lastHoldEndedAt = nil
        }
    }

    /// Handles a tap trigger. Returns a `PulseSchedule` when additional visual
    /// pulse time is needed to satisfy `pulseFloor`, or `nil` when disabled or
    /// when a sustained press-and-hold already exceeded `pulseFloor`.
    @discardableResult
    public mutating func triggerPulse(
        isEnabled: Bool,
        pulseFloor: Duration,
        emitHaptic: Bool,
        now: ContinuousClock.Instant = .now
    ) -> PulseSchedule? {
        guard isEnabled else { return nil }

        if emitHaptic {
            hapticRevision &+= 1
        }

        let alreadyVisibleHold: Duration
        if isHeld, let startedAt = holdStartedAt {
            alreadyVisibleHold = max(.zero, startedAt.duration(to: now))
        } else if let endedAt = lastHoldEndedAt,
                  let heldDuration = lastHoldDuration,
                  endedAt.duration(to: now) <= Self.holdToTriggerGraceWindow {
            alreadyVisibleHold = max(.zero, heldDuration)
        } else {
            alreadyVisibleHold = .zero
        }

        lastHoldDuration = nil
        lastHoldEndedAt = nil

        let remaining = pulseFloor - alreadyVisibleHold
        guard remaining > .zero else {
            return nil
        }

        pulseGeneration &+= 1
        isPulsing = true
        return PulseSchedule(generation: pulseGeneration, duration: remaining)
    }

    /// Ends the active pulse only if no newer tap has superseded `generation`.
    public mutating func finishPulse(generation: UInt64) {
        guard pulseGeneration == generation else { return }
        isPulsing = false
    }

    /// Clears all transient press state (e.g., on `.onDisappear`).
    public mutating func reset() {
        isHeld = false
        isPulsing = false
        pulseGeneration &+= 1
        holdStartedAt = nil
        lastHoldDuration = nil
        lastHoldEndedAt = nil
    }
}

/// Pure state machine preventing macOS stale hover highlights when controls
/// disable themselves, open sheets/popovers, or leave the view hierarchy.
public struct UPicMacPointerState: Sendable, Equatable {
    public private(set) var isHovered = false

    public init() {}

    public mutating func setHovered(_ hovered: Bool, isEnabled: Bool) {
        isHovered = isEnabled && hovered
    }

    public mutating func handleEnabledChange(_ isEnabled: Bool) {
        if !isEnabled {
            isHovered = false
        }
    }

    public mutating func reset() {
        isHovered = false
    }

    public func effectiveHovered(isEnabled: Bool) -> Bool {
        isEnabled && isHovered
    }

    public func effectivePressed(_ isPressed: Bool, isEnabled: Bool) -> Bool {
        isEnabled && isPressed
    }
}

// MARK: - Cross-Platform Haptics

/// Semantic haptic palette mapped to SwiftUI `.sensoryFeedback` on iOS and
/// compiled as a zero-overhead no-op on macOS.
public enum UPicHaptic: String, Sendable, Hashable, CaseIterable {
    case none
    case lightImpact
    case mediumImpact
    case selection
    case success
    case warning
    case error

    #if os(iOS)
    public var sensoryFeedback: SensoryFeedback? {
        switch self {
        case .none: nil
        case .lightImpact: .impact(weight: .light, intensity: 0.65)
        case .mediumImpact: .impact(weight: .medium, intensity: 0.65)
        case .selection: .selection
        case .success: .success
        case .warning: .warning
        case .error: .error
        }
    }
    #endif
}

#if os(iOS)
private struct UPicStaticSensoryFeedbackModifier<Trigger: Equatable>: ViewModifier {
    let haptic: UPicHaptic
    let trigger: Trigger

    func body(content: Content) -> some View {
        content.sensoryFeedback(trigger: trigger) { _, _ in
            haptic.sensoryFeedback
        }
    }
}

private struct UPicDynamicSensoryFeedbackModifier<Trigger: Equatable>: ViewModifier {
    let trigger: Trigger
    let feedback: (Trigger, Trigger) -> UPicHaptic

    func body(content: Content) -> some View {
        content.sensoryFeedback(trigger: trigger) { oldValue, newValue in
            feedback(oldValue, newValue).sensoryFeedback
        }
    }
}
#endif

public extension View {
    /// Plays `haptic` via SwiftUI `.sensoryFeedback` whenever `trigger` changes on iOS.
    /// Compiles as a no-op on macOS and preserves structural view identity for `.none`.
    @ViewBuilder
    func upicSensoryFeedback<T: Equatable>(
        _ haptic: UPicHaptic,
        trigger: T
    ) -> some View {
        #if os(iOS)
        modifier(UPicStaticSensoryFeedbackModifier(haptic: haptic, trigger: trigger))
        #else
        self
        #endif
    }

    /// Plays a transition-dependent `UPicHaptic` whenever `trigger` changes on iOS.
    /// Compiles as a no-op on macOS.
    @ViewBuilder
    func upicSensoryFeedback<T: Equatable>(
        trigger: T,
        _ feedback: @escaping (_ oldValue: T, _ newValue: T) -> UPicHaptic
    ) -> some View {
        #if os(iOS)
        modifier(UPicDynamicSensoryFeedbackModifier(trigger: trigger, feedback: feedback))
        #else
        self
        #endif
    }
}

/// Lightweight imperative haptic bridge strictly for non-View call sites
/// (such as `UPicIOSQuickActions`). Prefer `.upicSensoryFeedback` inside SwiftUI Views.
@MainActor
public enum UPicImperativeHaptics {
    public static func play(_ haptic: UPicHaptic) {
        #if os(iOS)
        switch haptic {
        case .none:
            break
        case .lightImpact:
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.prepare()
            generator.impactOccurred(intensity: 0.65)
        case .mediumImpact:
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.prepare()
            generator.impactOccurred(intensity: 0.65)
        case .selection:
            let generator = UISelectionFeedbackGenerator()
            generator.prepare()
            generator.selectionChanged()
        case .success:
            let generator = UINotificationFeedbackGenerator()
            generator.prepare()
            generator.notificationOccurred(.success)
        case .warning:
            let generator = UINotificationFeedbackGenerator()
            generator.prepare()
            generator.notificationOccurred(.warning)
        case .error:
            let generator = UINotificationFeedbackGenerator()
            generator.prepare()
            generator.notificationOccurred(.error)
        }
        #endif
    }
}

// MARK: - Internal Shape Rendering Helpers

private struct InteractionShapeFill: View {
    let shape: UPicInteractionShape
    let color: Color

    var body: some View {
        switch shape {
        case .roundedRectangle(let radius):
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(color)
        case .capsule:
            Capsule(style: .continuous).fill(color)
        case .circle:
            Circle().fill(color)
        }
    }
}

private struct InteractionShapeStroke: View {
    let shape: UPicInteractionShape
    let color: Color
    let lineWidth: CGFloat

    var body: some View {
        switch shape {
        case .roundedRectangle(let radius):
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(color, lineWidth: lineWidth)
        case .capsule:
            Capsule(style: .continuous)
                .strokeBorder(color, lineWidth: lineWidth)
        case .circle:
            Circle()
                .strokeBorder(color, lineWidth: lineWidth)
        }
    }
}

// MARK: - iOS / iPadOS Primitives

#if os(iOS)

private extension UPicIOSHoverEffectKind {
    var swiftUIHoverEffect: HoverEffect {
        switch self {
        case .lift: .lift
        case .highlight: .highlight
        }
    }
}

/// Invokes `View.hoverEffect(_: HoverEffect)` via a 1-argument bound method
/// reference so Swift cannot resolve to Xcode 27's `some CustomHoverEffect`
/// overload (whose `HoverEffect : CustomHoverEffect` witness table
/// `_$s7SwiftUI11HoverEffectVAA06CustomcD0AAWP` is absent on iOS 26.x).
private func upicApplyLegacyHoverEffect<R: View>(
    _ effect: HoverEffect,
    using modifier: (HoverEffect) -> R
) -> R {
    modifier(effect)
}

private struct UPicHoverEffectModifier: ViewModifier {
    let effect: HoverEffect
    let isEnabled: Bool
    @Environment(\.isHoverEffectEnabled) private var isHoverEffectEnabled

    func body(content: Content) -> some View {
        upicApplyLegacyHoverEffect(effect, using: content.hoverEffect)
            .hoverEffectDisabled(!(isEnabled && isHoverEffectEnabled))
    }
}

private extension View {
    func upicHoverEffect(_ effect: HoverEffect, isEnabled: Bool) -> some View {
        modifier(UPicHoverEffectModifier(effect: effect, isEnabled: isEnabled))
    }
}

private struct UPicIOSPressVisualModifier: ViewModifier {
    let kind: UPicInteractionSurfaceKind
    let shape: UPicInteractionShape
    let isHighlighted: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let scrimColor = UPicInteractionTokens.pressScrim(for: kind, colorScheme: colorScheme).color
        let scrimAnimation: Animation = isHighlighted
            ? .easeOut(duration: UPicInteractionTokens.iosPressInDuration)
            : .easeOut(duration: UPicInteractionTokens.iosScrimReleaseDuration)
        let scale = UPicInteractionTokens.scale(
            for: kind,
            platform: .iOS,
            isPressed: isHighlighted,
            reduceMotion: reduceMotion
        )
        let scaleAnimation: Animation = isHighlighted
            ? .easeOut(duration: UPicInteractionTokens.iosPressInDuration)
            : .snappy(
                duration: UPicInteractionTokens.iosReleaseDuration,
                extraBounce: UPicInteractionTokens.iosReleaseExtraBounce
            )

        if kind == .formRow {
            // Zero layout expansion inside iOS Form cells while giving crisp
            // UITableViewCell-style press highlight around the row content.
            content
                .background {
                    InteractionShapeFill(shape: shape, color: scrimColor)
                        .padding(.horizontal, -10)
                        .padding(.vertical, -6)
                        .opacity(isHighlighted ? 1 : 0)
                        .allowsHitTesting(false)
                        .animation(scrimAnimation, value: isHighlighted)
                }
        } else {
            content
                .overlay {
                    ZStack {
                        InteractionShapeFill(shape: shape, color: scrimColor)
                        if kind == .primaryHero {
                            InteractionShapeStroke(
                                shape: shape,
                                color: UPicInteractionTokens.primaryHeroPressedRimBoost.color,
                                lineWidth: 1
                            )
                        } else if kind == .surfaceTile || kind == .surfaceBar {
                            InteractionShapeStroke(
                                shape: shape,
                                color: UPicInteractionTokens.surfacePressedBorderReinforcement(for: colorScheme).color,
                                lineWidth: 0.5
                            )
                        }
                    }
                    .opacity(isHighlighted ? 1 : 0)
                    .allowsHitTesting(false)
                    .animation(scrimAnimation, value: isHighlighted)
                }
                .animation(scaleAnimation) { view in
                    view.scaleEffect(scale)
                }
        }
    }
}

private struct PressStateRelayStyle: ButtonStyle {
    @Binding var highlightState: UPicPressHighlightState
    let isEnabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in
                highlightState.setHeld(pressed, isEnabled: isEnabled, now: .now)
            }
    }
}

/// Primary tactile `PrimitiveButtonStyle` for iOS/iPadOS `Button`s inside or
/// outside `ScrollView`s.
///
/// Uses a dual-trigger highlight engine (live `isPressed` relay + fast-tap pulse
/// floor) so fast taps inside `UIScrollView` always deliver crisp, immediate
/// visual and optional haptic feedback without disabling `delaysContentTouches`
/// or animating sibling layout updates.
public struct UPicTactileButtonStyle: PrimitiveButtonStyle {
    public let kind: UPicInteractionSurfaceKind
    public let shape: UPicInteractionShape
    public let haptic: UPicHaptic

    public init(
        _ kind: UPicInteractionSurfaceKind,
        shape: UPicInteractionShape? = nil,
        haptic: UPicHaptic = .none
    ) {
        self.kind = kind
        self.shape = shape ?? UPicInteractionTokens.defaultShape(for: kind, platform: .iOS)
        self.haptic = haptic
    }

    public init(
        _ kind: UPicInteractionSurfaceKind,
        cornerRadius: CGFloat,
        haptic: UPicHaptic = .none
    ) {
        self.kind = kind
        self.shape = .roundedRectangle(cornerRadius)
        self.haptic = haptic
    }

    public func makeBody(configuration: Configuration) -> some View {
        UPicTactileButtonBody(
            configuration: configuration,
            kind: kind,
            shape: shape,
            haptic: haptic
        )
    }
}

private struct UPicTactileButtonBody: View {
    let configuration: PrimitiveButtonStyleConfiguration
    let kind: UPicInteractionSurfaceKind
    let shape: UPicInteractionShape
    let haptic: UPicHaptic

    @Environment(\.isEnabled) private var isEnabled
    @State private var highlightState = UPicPressHighlightState()
    @State private var pulseTask: Task<Void, Never>?

    var body: some View {
        let isHighlighted = highlightState.isHighlighted(isEnabled: isEnabled)
        let hoverEffect = UPicInteractionTokens.iosHoverEffectKind(for: kind).swiftUIHoverEffect

        Button(role: configuration.role) {
            guard isEnabled else { return }
            triggerPulse()
            configuration.trigger()
        } label: {
            configuration.label
                .modifier(
                    UPicIOSPressVisualModifier(
                        kind: kind,
                        shape: shape,
                        isHighlighted: isHighlighted
                    )
                )
        }
        .buttonStyle(PressStateRelayStyle(highlightState: $highlightState, isEnabled: isEnabled))
        .contentShape(.hoverEffect, shape.anyShape)
        .upicHoverEffect(hoverEffect, isEnabled: isEnabled)
        .upicSensoryFeedback(haptic, trigger: highlightState.hapticRevision)
        .onChange(of: isEnabled) { _, enabled in
            highlightState.handleEnabledChange(enabled)
        }
        .onDisappear {
            pulseTask?.cancel()
            pulseTask = nil
            highlightState.reset()
        }
    }

    private func triggerPulse() {
        let floor = UPicInteractionTokens.iosPulseFloor(for: kind)
        guard let schedule = highlightState.triggerPulse(
            isEnabled: isEnabled,
            pulseFloor: floor,
            emitHaptic: haptic != .none,
            now: .now
        ) else { return }

        pulseTask?.cancel()
        pulseTask = Task { @MainActor in
            do {
                try await Task.sleep(for: schedule.duration)
            } catch {
                return
            }
            highlightState.finishPulse(generation: schedule.generation)
        }
    }
}

/// Passive `ButtonStyle` for `Menu` (`.menuStyle(.button)`) and `ShareLink`
/// where a `PrimitiveButtonStyle` must NOT intercept the system trigger.
///
/// Shares the exact same clipped adaptive scrim, scoped scale, Reduce Motion,
/// `isEnabled`, and iPadOS `.hoverEffect` tokens as `UPicTactileButtonStyle`.
/// Use `.formRow` inside iOS `Form` to avoid the ~250pt `Form`+`Menu` vertical
/// expansion trap while delivering crisp row press feedback.
public struct UPicPassivePressButtonStyle: ButtonStyle {
    public let kind: UPicInteractionSurfaceKind
    public let shape: UPicInteractionShape

    public init(
        _ kind: UPicInteractionSurfaceKind,
        shape: UPicInteractionShape? = nil
    ) {
        self.kind = kind
        self.shape = shape ?? UPicInteractionTokens.defaultShape(for: kind, platform: .iOS)
    }

    public init(
        _ kind: UPicInteractionSurfaceKind,
        cornerRadius: CGFloat
    ) {
        self.kind = kind
        self.shape = .roundedRectangle(cornerRadius)
    }

    public func makeBody(configuration: Configuration) -> some View {
        UPicPassivePressButtonBody(
            configuration: configuration,
            kind: kind,
            shape: shape
        )
    }
}

private struct UPicPassivePressButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: UPicInteractionSurfaceKind
    let shape: UPicInteractionShape

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let isHighlighted = isEnabled && configuration.isPressed
        let hoverEffect = UPicInteractionTokens.iosHoverEffectKind(for: kind).swiftUIHoverEffect

        configuration.label
            .modifier(
                UPicIOSPressVisualModifier(
                    kind: kind,
                    shape: shape,
                    isHighlighted: isHighlighted
                )
            )
            .contentShape(.hoverEffect, shape.anyShape)
            .upicHoverEffect(hoverEffect, isEnabled: isEnabled)
    }
}

/// Floating circular Liquid Glass icon button style reserved strictly for
/// overlay controls floating above media/thumbnails (e.g., `CopyLinkButton(elevatedBackdrop: true)`).
///
/// Combines iOS 26 interactive Liquid Glass lensing with the dual-trigger
/// fast-tap pulse floor so taps inside scrolling galleries remain crisp.
public struct UPicFloatingGlassIconButtonStyle: PrimitiveButtonStyle {
    public let diameter: CGFloat
    public let hitTargetSize: CGFloat
    public let tint: Color?
    public let haptic: UPicHaptic

    public init(
        diameter: CGFloat = 34,
        hitTargetSize: CGFloat = 44,
        tint: Color? = nil,
        haptic: UPicHaptic = .none
    ) {
        self.diameter = diameter
        self.hitTargetSize = hitTargetSize
        self.tint = tint
        self.haptic = haptic
    }

    public func makeBody(configuration: Configuration) -> some View {
        UPicFloatingGlassIconButtonBody(
            configuration: configuration,
            diameter: diameter,
            hitTargetSize: hitTargetSize,
            tint: tint,
            haptic: haptic
        )
    }
}

private struct UPicFloatingGlassIconButtonBody: View {
    let configuration: PrimitiveButtonStyleConfiguration
    let diameter: CGFloat
    let hitTargetSize: CGFloat
    let tint: Color?
    let haptic: UPicHaptic

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var highlightState = UPicPressHighlightState()
    @State private var pulseTask: Task<Void, Never>?

    var body: some View {
        let isHighlighted = highlightState.isHighlighted(isEnabled: isEnabled)
        let scrimColor = UPicInteractionTokens.pressScrim(for: .compactPill, colorScheme: colorScheme).color
        let scale = UPicInteractionTokens.scale(
            for: .compactPill,
            platform: .iOS,
            isPressed: isHighlighted,
            reduceMotion: reduceMotion
        )
        let scaleAnimation: Animation = isHighlighted
            ? .easeOut(duration: UPicInteractionTokens.iosPressInDuration)
            : .snappy(
                duration: UPicInteractionTokens.iosReleaseDuration,
                extraBounce: UPicInteractionTokens.iosReleaseExtraBounce
            )
        let scrimAnimation: Animation = isHighlighted
            ? .easeOut(duration: UPicInteractionTokens.iosPressInDuration)
            : .easeOut(duration: UPicInteractionTokens.iosScrimReleaseDuration)

        Button(role: configuration.role) {
            guard isEnabled else { return }
            triggerPulse()
            configuration.trigger()
        } label: {
            configuration.label
                .frame(width: diameter, height: diameter)
                .glassEffect(Glass.regular.tint(tint).interactive(isEnabled), in: Circle())
                .overlay {
                    Circle()
                        .fill(scrimColor)
                        .opacity(isHighlighted ? 0.65 : 0)
                        .allowsHitTesting(false)
                        .animation(scrimAnimation, value: isHighlighted)
                }
                .animation(scaleAnimation) { view in
                    view.scaleEffect(scale)
                }
                .frame(minWidth: hitTargetSize, minHeight: hitTargetSize)
                .contentShape(Circle())
        }
        .buttonStyle(PressStateRelayStyle(highlightState: $highlightState, isEnabled: isEnabled))
        .contentShape(.hoverEffect, Circle())
        .upicHoverEffect(.highlight, isEnabled: isEnabled)
        .upicSensoryFeedback(haptic, trigger: highlightState.hapticRevision)
        .onChange(of: isEnabled) { _, enabled in
            highlightState.handleEnabledChange(enabled)
        }
        .onDisappear {
            pulseTask?.cancel()
            pulseTask = nil
            highlightState.reset()
        }
    }

    private func triggerPulse() {
        let floor = UPicInteractionTokens.iosPulseFloor(for: .compactPill)
        guard let schedule = highlightState.triggerPulse(
            isEnabled: isEnabled,
            pulseFloor: floor,
            emitHaptic: haptic != .none,
            now: .now
        ) else { return }

        pulseTask?.cancel()
        pulseTask = Task { @MainActor in
            do {
                try await Task.sleep(for: schedule.duration)
            } catch {
                return
            }
            highlightState.finishPulse(generation: schedule.generation)
        }
    }
}

/// Helper modifier for non-`Button` floating circular media controls (such as
/// a floating `Menu` icon over a preview) that should match `UPicFloatingGlassIconButtonStyle`.
private struct UPicFloatingGlassCircleModifier: ViewModifier {
    let diameter: CGFloat
    let hitTargetSize: CGFloat
    let tint: Color?
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .frame(width: diameter, height: diameter)
            .glassEffect(Glass.regular.tint(tint).interactive(isEnabled), in: Circle())
            .frame(minWidth: hitTargetSize, minHeight: hitTargetSize)
            .contentShape(Circle())
            .contentShape(.hoverEffect, Circle())
            .upicHoverEffect(.highlight, isEnabled: isEnabled)
    }
}

public extension View {
    func upicFloatingGlassCircle(
        diameter: CGFloat = 34,
        hitTargetSize: CGFloat = 44,
        tint: Color? = nil
    ) -> some View {
        modifier(
            UPicFloatingGlassCircleModifier(
                diameter: diameter,
                hitTargetSize: hitTargetSize,
                tint: tint
            )
        )
    }
}

#endif

// MARK: - macOS Hover + Active Press Primitives

#if os(macOS)

/// Unified Hover + Active Press `ButtonStyle` for macOS cards, hero CTAs,
/// tiles, bars, and photographic media buttons.
public struct MacCardButtonStyle: ButtonStyle {
    public let kind: UPicInteractionSurfaceKind
    public let cornerRadius: CGFloat
    public let hoverTint: Color

    public init(
        _ kind: UPicInteractionSurfaceKind = .surfaceTile,
        cornerRadius: CGFloat? = nil,
        hoverTint: Color = UPicInteractionTokens.defaultHoverTint
    ) {
        self.kind = kind
        self.cornerRadius = cornerRadius ?? UPicInteractionTokens.defaultCornerRadius(for: kind, platform: .macOS)
        self.hoverTint = hoverTint
    }

    public init(
        kind: UPicInteractionSurfaceKind,
        cornerRadius: CGFloat? = nil,
        hoverTint: Color = UPicInteractionTokens.defaultHoverTint
    ) {
        self.kind = kind
        self.cornerRadius = cornerRadius ?? UPicInteractionTokens.defaultCornerRadius(for: kind, platform: .macOS)
        self.hoverTint = hoverTint
    }

    public func makeBody(configuration: Configuration) -> some View {
        MacCardButtonBody(
            configuration: configuration,
            kind: kind,
            cornerRadius: cornerRadius,
            hoverTint: hoverTint
        )
    }
}

private struct MacCardButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: UPicInteractionSurfaceKind
    let cornerRadius: CGFloat
    let hoverTint: Color

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var pointerState = UPicMacPointerState()

    var body: some View {
        let isHovered = pointerState.effectiveHovered(isEnabled: isEnabled)
        let isPressed = pointerState.effectivePressed(configuration.isPressed, isEnabled: isEnabled)
        let shape = UPicInteractionShape.roundedRectangle(cornerRadius)

        let overlayFillColor: Color = {
            if isPressed {
                return UPicInteractionTokens.pressScrim(for: kind, colorScheme: colorScheme).color
            }
            if isHovered {
                return UPicInteractionTokens.macCardHoverFill(for: kind, colorScheme: colorScheme).color
            }
            return .clear
        }()

        let borderColor: Color = {
            if kind == .primaryHero {
                if isPressed { return UPicInteractionTokens.primaryHeroMacPressRim.color }
                if isHovered { return UPicInteractionTokens.primaryHeroMacHoverRim.color }
                return .clear
            }
            if isPressed { return hoverTint.opacity(UPicInteractionTokens.macPressBorderOpacity) }
            if isHovered { return hoverTint.opacity(UPicInteractionTokens.macHoverBorderOpacity) }
            return .clear
        }()

        let overlayAnimation: Animation = isPressed
            ? .easeOut(duration: UPicInteractionTokens.macPressInDuration)
            : .easeOut(duration: UPicInteractionTokens.macReleaseDuration)

        let scale = UPicInteractionTokens.scale(
            for: kind,
            platform: .macOS,
            isPressed: isPressed,
            reduceMotion: reduceMotion
        )

        configuration.label
            .overlay {
                ZStack {
                    InteractionShapeFill(shape: shape, color: overlayFillColor)
                    InteractionShapeStroke(shape: shape, color: borderColor, lineWidth: 1)
                }
                .allowsHitTesting(false)
                .animation(overlayAnimation, value: isPressed)
                .animation(.easeOut(duration: UPicInteractionTokens.macHoverDuration), value: isHovered)
            }
            .animation(overlayAnimation) { view in
                view.scaleEffect(scale)
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { pointerState.setHovered($0, isEnabled: isEnabled) }
            .onChange(of: isEnabled) { _, enabled in
                pointerState.handleEnabledChange(enabled)
            }
            .onDisappear {
                pointerState.reset()
            }
    }
}

/// Unified Hover + Active Press `ButtonStyle` for macOS list rows, sidebar rows,
/// settings rows, and disclosure rows (no scale per Apple HIG).
public struct MacRowButtonStyle: ButtonStyle {
    public let cornerRadius: CGFloat
    public let isSelected: Bool
    public let selectedTint: Color

    public init(
        cornerRadius: CGFloat = UPicInteractionTokens.macRowRadius,
        isSelected: Bool = false,
        selectedTint: Color = UPicInteractionTokens.defaultHoverTint
    ) {
        self.cornerRadius = cornerRadius
        self.isSelected = isSelected
        self.selectedTint = selectedTint
    }

    public func makeBody(configuration: Configuration) -> some View {
        MacRowButtonBody(
            configuration: configuration,
            cornerRadius: cornerRadius,
            isSelected: isSelected,
            selectedTint: selectedTint
        )
    }
}

private struct MacRowButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let cornerRadius: CGFloat
    let isSelected: Bool
    let selectedTint: Color

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var pointerState = UPicMacPointerState()

    var body: some View {
        let isHovered = pointerState.effectiveHovered(isEnabled: isEnabled)
        let isPressed = pointerState.effectivePressed(configuration.isPressed, isEnabled: isEnabled)
        let shape = UPicInteractionShape.roundedRectangle(cornerRadius)

        let backgroundColor: Color = {
            if isSelected {
                let alpha = UPicInteractionTokens.macSelectedRowFillOpacity(
                    for: colorScheme,
                    isHovered: isHovered,
                    isPressed: isPressed
                )
                return selectedTint.opacity(alpha)
            }
            if isPressed {
                return UPicInteractionTokens.macRowPressFill(for: colorScheme).color
            }
            if isHovered {
                return UPicInteractionTokens.macRowHoverFill(for: colorScheme).color
            }
            return .clear
        }()

        let borderColor: Color = isSelected
            ? selectedTint.opacity(
                UPicInteractionTokens.macSelectedRowBorderOpacity(
                    isHovered: isHovered,
                    isPressed: isPressed
                )
            )
            : .clear

        let fillAnimation: Animation = isPressed
            ? .easeOut(duration: UPicInteractionTokens.macPressInDuration)
            : .easeOut(duration: UPicInteractionTokens.macHoverDuration)

        configuration.label
            .background {
                InteractionShapeFill(shape: shape, color: backgroundColor)
                    .animation(fillAnimation, value: isPressed)
                    .animation(.easeOut(duration: UPicInteractionTokens.macHoverDuration), value: isHovered)
                    .animation(.easeOut(duration: UPicInteractionTokens.macHoverDuration), value: isSelected)
            }
            .overlay {
                InteractionShapeStroke(shape: shape, color: borderColor, lineWidth: 1)
                    .allowsHitTesting(false)
                    .animation(fillAnimation, value: isPressed)
                    .animation(.easeOut(duration: UPicInteractionTokens.macHoverDuration), value: isHovered)
                    .animation(.easeOut(duration: UPicInteractionTokens.macHoverDuration), value: isSelected)
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { pointerState.setHovered($0, isEnabled: isEnabled) }
            .onChange(of: isEnabled) { _, enabled in
                pointerState.handleEnabledChange(enabled)
            }
            .onDisappear {
                pointerState.reset()
            }
    }
}

/// Unified Hover + Active Press `ButtonStyle` for macOS filter chips, template
/// chips, target issue pills, job cancel/retry capsules, and workspace tab pills.
public struct MacPillButtonStyle: ButtonStyle {
    public let shape: UPicInteractionShape
    public let hoverTint: Color?

    public init(
        cornerRadius: CGFloat? = nil,
        hoverTint: Color? = nil
    ) {
        self.shape = cornerRadius.map { .roundedRectangle($0) } ?? .capsule
        self.hoverTint = hoverTint
    }

    public init(
        shape: UPicInteractionShape,
        hoverTint: Color? = nil
    ) {
        self.shape = shape
        self.hoverTint = hoverTint
    }

    public func makeBody(configuration: Configuration) -> some View {
        MacPillButtonBody(
            configuration: configuration,
            shape: shape,
            hoverTint: hoverTint
        )
    }
}

private struct MacPillButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let shape: UPicInteractionShape
    let hoverTint: Color?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var pointerState = UPicMacPointerState()

    var body: some View {
        let isHovered = pointerState.effectiveHovered(isEnabled: isEnabled)
        let isPressed = pointerState.effectivePressed(configuration.isPressed, isEnabled: isEnabled)

        let overlayFillColor: Color = {
            if isPressed {
                return UPicInteractionTokens.pressScrim(for: .compactPill, colorScheme: colorScheme).color
            }
            if isHovered {
                if let hoverTint {
                    return hoverTint.opacity(colorScheme == .dark ? 0.12 : 0.08)
                }
                return UPicInteractionTokens.macPillHoverFill(for: colorScheme).color
            }
            return .clear
        }()

        let borderColor: Color = {
            guard let hoverTint else { return .clear }
            if isPressed { return hoverTint.opacity(UPicInteractionTokens.macPressBorderOpacity) }
            if isHovered { return hoverTint.opacity(UPicInteractionTokens.macHoverBorderOpacity) }
            return .clear
        }()

        let pressAnimation: Animation = isPressed
            ? .easeOut(duration: UPicInteractionTokens.macPressInDuration)
            : .easeOut(duration: UPicInteractionTokens.macReleaseDuration)

        let scale = UPicInteractionTokens.macPillScale(
            isPressed: isPressed,
            reduceMotion: reduceMotion
        )

        configuration.label
            .overlay {
                ZStack {
                    InteractionShapeFill(shape: shape, color: overlayFillColor)
                    InteractionShapeStroke(shape: shape, color: borderColor, lineWidth: 1)
                }
                .allowsHitTesting(false)
                .animation(pressAnimation, value: isPressed)
                .animation(.easeOut(duration: UPicInteractionTokens.macHoverDuration), value: isHovered)
            }
            .animation(pressAnimation) { view in
                view.scaleEffect(scale)
            }
            .contentShape(shape.anyShape)
            .onHover { pointerState.setHovered($0, isEnabled: isEnabled) }
            .onChange(of: isEnabled) { _, enabled in
                pointerState.handleEnabledChange(enabled)
            }
            .onDisappear {
                pointerState.reset()
            }
    }
}

/// Unified Hover + Active Press `ButtonStyle` for macOS icon buttons
/// (dismiss `×`, inline/floating `CopyLinkButton`, `?` help, sidebar footer
/// buttons, zoom buttons, eye toggle).
public struct MacIconButtonStyle: ButtonStyle {
    public let shape: UPicInteractionShape
    public let minSize: CGFloat?
    public let elevated: Bool

    public init(
        cornerRadius: CGFloat = 6,
        minSize: CGFloat? = nil,
        elevated: Bool = false
    ) {
        self.shape = .roundedRectangle(cornerRadius)
        self.minSize = minSize
        self.elevated = elevated
    }

    public init(
        shape: UPicInteractionShape,
        minSize: CGFloat? = nil,
        elevated: Bool = false
    ) {
        self.shape = shape
        self.minSize = minSize
        self.elevated = elevated
    }

    public func makeBody(configuration: Configuration) -> some View {
        MacIconButtonBody(
            configuration: configuration,
            shape: shape,
            minSize: minSize,
            elevated: elevated
        )
    }
}

private struct MacIconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let shape: UPicInteractionShape
    let minSize: CGFloat?
    let elevated: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var pointerState = UPicMacPointerState()

    var body: some View {
        let isHovered = pointerState.effectiveHovered(isEnabled: isEnabled)
        let isPressed = pointerState.effectivePressed(configuration.isPressed, isEnabled: isEnabled)

        let pressAnimation: Animation = isPressed
            ? .easeOut(duration: UPicInteractionTokens.macPressInDuration)
            : .easeOut(duration: UPicInteractionTokens.macReleaseDuration)

        let scale = UPicInteractionTokens.scale(
            for: .compactPill,
            platform: .macOS,
            isPressed: isPressed,
            reduceMotion: reduceMotion
        )

        let baseLabel = Group {
            if let minSize {
                configuration.label
                    .frame(minWidth: minSize, minHeight: minSize)
            } else {
                configuration.label
            }
        }

        Group {
            if elevated {
                // Floating over media with an opaque material disc: render hover
                // sheen + press scrim cleanly on top of the surface.
                let overlayFill: Color = {
                    if isPressed {
                        return UPicInteractionTokens.macElevatedIconPressFill(for: colorScheme).color
                    }
                    if isHovered {
                        return UPicInteractionTokens.macElevatedIconHoverFill(for: colorScheme).color
                    }
                    return .clear
                }()
                let rimColor: Color = isPressed
                    ? Color.white.opacity(0.65)
                    : (isHovered ? Color.white.opacity(0.55) : .clear)

                baseLabel
                    .overlay {
                        ZStack {
                            InteractionShapeFill(shape: shape, color: overlayFill)
                            InteractionShapeStroke(shape: shape, color: rimColor, lineWidth: 1)
                        }
                        .allowsHitTesting(false)
                        .animation(pressAnimation, value: isPressed)
                        .animation(.easeOut(duration: UPicInteractionTokens.macHoverDuration), value: isHovered)
                    }
            } else {
                // Inline bare glyph: render hover/press fill behind the symbol so
                // the glyph stays razor sharp.
                let backgroundFill: Color = {
                    if isPressed {
                        return UPicInteractionTokens.macIconPressFill(for: colorScheme).color
                    }
                    if isHovered {
                        return UPicInteractionTokens.macIconHoverFill(for: colorScheme).color
                    }
                    return .clear
                }()

                baseLabel
                    .background {
                        InteractionShapeFill(shape: shape, color: backgroundFill)
                            .animation(pressAnimation, value: isPressed)
                            .animation(.easeOut(duration: UPicInteractionTokens.macHoverDuration), value: isHovered)
                    }
            }
        }
        .animation(pressAnimation) { view in
            view.scaleEffect(scale)
        }
        .contentShape(shape.anyShape)
        .onHover { pointerState.setHovered($0, isEnabled: isEnabled) }
        .onChange(of: isEnabled) { _, enabled in
            pointerState.handleEnabledChange(enabled)
        }
        .onDisappear {
            pointerState.reset()
        }
    }
}

/// Unified Hover + Active Press `ButtonStyle` for macOS `Menu` triggers
/// (`targetPicker`, `history.outputFormat`, inline copy-as menus) used with `.menuStyle(.button)`.
public struct MacMenuPressStyle: ButtonStyle {
    public let shape: UPicInteractionShape
    public let hoverTint: Color?

    public init(
        cornerRadius: CGFloat = UPicInteractionTokens.macControlRadius,
        hoverTint: Color? = UPicInteractionTokens.defaultHoverTint
    ) {
        self.shape = .roundedRectangle(cornerRadius)
        self.hoverTint = hoverTint
    }

    public init(
        shape: UPicInteractionShape,
        hoverTint: Color? = UPicInteractionTokens.defaultHoverTint
    ) {
        self.shape = shape
        self.hoverTint = hoverTint
    }

    public func makeBody(configuration: Configuration) -> some View {
        MacMenuPressBody(
            configuration: configuration,
            shape: shape,
            hoverTint: hoverTint
        )
    }
}

private struct MacMenuPressBody: View {
    let configuration: ButtonStyleConfiguration
    let shape: UPicInteractionShape
    let hoverTint: Color?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var pointerState = UPicMacPointerState()

    var body: some View {
        let isHovered = pointerState.effectiveHovered(isEnabled: isEnabled)
        let isPressed = pointerState.effectivePressed(configuration.isPressed, isEnabled: isEnabled)

        let overlayFillColor: Color = {
            if isPressed {
                return hoverTint == nil
                    ? UPicInteractionTokens.macRowPressFill(for: colorScheme).color
                    : UPicInteractionTokens.macMenuPressFill(for: colorScheme).color
            }
            if isHovered {
                return hoverTint == nil
                    ? UPicInteractionTokens.macRowHoverFill(for: colorScheme).color
                    : UPicInteractionTokens.macMenuHoverFill(for: colorScheme).color
            }
            return .clear
        }()

        let borderColor: Color = {
            guard let hoverTint else { return .clear }
            if isPressed { return hoverTint.opacity(UPicInteractionTokens.macPressBorderOpacity) }
            if isHovered { return hoverTint.opacity(UPicInteractionTokens.macHoverBorderOpacity) }
            return .clear
        }()

        let pressAnimation: Animation = isPressed
            ? .easeOut(duration: UPicInteractionTokens.macPressInDuration)
            : .easeOut(duration: UPicInteractionTokens.macReleaseDuration)

        let scale = UPicInteractionTokens.macMenuScale(
            isPressed: isPressed,
            reduceMotion: reduceMotion
        )

        configuration.label
            .overlay {
                ZStack {
                    InteractionShapeFill(shape: shape, color: overlayFillColor)
                    InteractionShapeStroke(shape: shape, color: borderColor, lineWidth: 1)
                }
                .allowsHitTesting(false)
                .animation(pressAnimation, value: isPressed)
                .animation(.easeOut(duration: UPicInteractionTokens.macHoverDuration), value: isHovered)
            }
            .animation(pressAnimation) { view in
                view.scaleEffect(scale)
            }
            .contentShape(shape.anyShape)
            .onHover { pointerState.setHovered($0, isEnabled: isEnabled) }
            .onChange(of: isEnabled) { _, enabled in
                pointerState.handleEnabledChange(enabled)
            }
            .onDisappear {
                pointerState.reset()
            }
    }
}

#endif
