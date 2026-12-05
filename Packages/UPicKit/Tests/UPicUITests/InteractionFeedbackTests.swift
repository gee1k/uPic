import Foundation
import SwiftUI
import Testing
@testable import UPicUI
#if os(macOS)
import AppKit
#endif

struct InteractionFeedbackTests {

    // MARK: - Adaptive Light / Dark Scrims

    @Test func pressScrimMatchesHIGContrastDirectionAcrossAllSurfaceKinds() {
        // Primary hero: darkens rich cyan-to-azure gradient in both modes.
        #expect(UPicInteractionTokens.pressScrim(for: .primaryHero, colorScheme: .light) == .black(0.13))
        #expect(UPicInteractionTokens.pressScrim(for: .primaryHero, colorScheme: .dark) == .black(0.18))

        // Opaque surface tiles & bars: darken in Light Mode (#FFFFFF -> #E9E9E9),
        // lighten in Dark Mode (#1C1C1E -> #323234) per Apple Dark Mode HIG.
        for kind in [UPicInteractionSurfaceKind.surfaceTile, .surfaceBar] {
            let light = UPicInteractionTokens.pressScrim(for: kind, colorScheme: .light)
            let dark = UPicInteractionTokens.pressScrim(for: kind, colorScheme: .dark)
            #expect(light == .black(0.085))
            #expect(dark == .white(0.095))
        }

        // Media thumbnails: consistent photographic dark press scrim in both modes.
        #expect(UPicInteractionTokens.pressScrim(for: .media, colorScheme: .light) == .black(0.16))
        #expect(UPicInteractionTokens.pressScrim(for: .media, colorScheme: .dark) == .black(0.16))

        // Compact pills: crisp adaptive scrim.
        #expect(UPicInteractionTokens.pressScrim(for: .compactPill, colorScheme: .light) == .black(0.10))
        #expect(UPicInteractionTokens.pressScrim(for: .compactPill, colorScheme: .dark) == .white(0.14))

        // List rows and Form rows: crisp UITableViewCell-style highlight.
        for kind in [UPicInteractionSurfaceKind.listRow, .formRow] {
            #expect(UPicInteractionTokens.pressScrim(for: kind, colorScheme: .light) == .black(0.065))
            #expect(UPicInteractionTokens.pressScrim(for: kind, colorScheme: .dark) == .white(0.085))
        }
    }

    @Test func macHoverAndPressFillsEscalateFromHoverToPressInBothColorSchemes() {
        for scheme in [ColorScheme.light, .dark] {
            let expectedBase: UPicInteractionTone.Base = scheme == .dark ? .white : .black

            let rowHover = UPicInteractionTokens.macRowHoverFill(for: scheme)
            let rowPress = UPicInteractionTokens.macRowPressFill(for: scheme)
            #expect(rowHover.base == expectedBase)
            #expect(rowPress.base == expectedBase)
            #expect(rowPress.opacity > rowHover.opacity)

            let iconHover = UPicInteractionTokens.macIconHoverFill(for: scheme)
            let iconPress = UPicInteractionTokens.macIconPressFill(for: scheme)
            #expect(iconHover.base == expectedBase)
            #expect(iconPress.base == expectedBase)
            #expect(iconPress.opacity > iconHover.opacity)

            let menuHover = UPicInteractionTokens.macMenuHoverFill(for: scheme)
            let menuPress = UPicInteractionTokens.macMenuPressFill(for: scheme)
            #expect(menuHover.base == expectedBase)
            #expect(menuPress.base == expectedBase)
            #expect(menuPress.opacity > menuHover.opacity)

            let selectedIdle = UPicInteractionTokens.macSelectedRowFillOpacity(for: scheme, isHovered: false, isPressed: false)
            let selectedHovered = UPicInteractionTokens.macSelectedRowFillOpacity(for: scheme, isHovered: true, isPressed: false)
            let selectedPressed = UPicInteractionTokens.macSelectedRowFillOpacity(for: scheme, isHovered: true, isPressed: true)
            #expect(selectedPressed > selectedHovered)
            #expect(selectedHovered > selectedIdle)
        }

        #expect(UPicInteractionTokens.macPressBorderOpacity > UPicInteractionTokens.macHoverBorderOpacity)
        #expect(
            UPicInteractionTokens.macSelectedRowBorderOpacity(isHovered: true, isPressed: true)
                > UPicInteractionTokens.macSelectedRowBorderOpacity(isHovered: true, isPressed: false)
        )
        #expect(
            UPicInteractionTokens.macSelectedRowBorderOpacity(isHovered: true, isPressed: false)
                > UPicInteractionTokens.macSelectedRowBorderOpacity(isHovered: false, isPressed: false)
        )
    }

    // MARK: - Scale & Reduce Motion

    @Test func scaleTokensMatchSpecificationAcrossPlatforms() {
        #expect(UPicInteractionTokens.pressedScale(for: .primaryHero, platform: .iOS) == 0.965)
        #expect(UPicInteractionTokens.pressedScale(for: .surfaceTile, platform: .iOS) == 0.965)
        #expect(UPicInteractionTokens.pressedScale(for: .surfaceBar, platform: .iOS) == 0.975)
        #expect(UPicInteractionTokens.pressedScale(for: .media, platform: .iOS) == 0.98)
        #expect(UPicInteractionTokens.pressedScale(for: .compactPill, platform: .iOS) == 0.94)
        #expect(UPicInteractionTokens.pressedScale(for: .listRow, platform: .iOS) == 1.0)
        #expect(UPicInteractionTokens.pressedScale(for: .formRow, platform: .iOS) == 1.0)

        #expect(UPicInteractionTokens.pressedScale(for: .primaryHero, platform: .macOS) == 0.985)
        #expect(UPicInteractionTokens.pressedScale(for: .surfaceTile, platform: .macOS) == 0.988)
        #expect(UPicInteractionTokens.pressedScale(for: .surfaceBar, platform: .macOS) == 0.992)
        #expect(UPicInteractionTokens.pressedScale(for: .media, platform: .macOS) == 0.99)
        #expect(UPicInteractionTokens.pressedScale(for: .compactPill, platform: .macOS) == 0.96)
        #expect(UPicInteractionTokens.pressedScale(for: .listRow, platform: .macOS) == 1.0)
        #expect(UPicInteractionTokens.pressedScale(for: .formRow, platform: .macOS) == 1.0)

        #expect(UPicInteractionTokens.macPillScale(isPressed: true, reduceMotion: false) == 0.97)
        #expect(UPicInteractionTokens.macMenuScale(isPressed: true, reduceMotion: false) == 0.99)
    }

    @Test func reduceMotionAndIdleStatesAlwaysKeepScaleAtOne() {
        for platform in UPicInteractionPlatform.allCases {
            for kind in UPicInteractionSurfaceKind.allCases {
                #expect(
                    UPicInteractionTokens.scale(
                        for: kind,
                        platform: platform,
                        isPressed: true,
                        reduceMotion: true
                    ) == 1.0
                )
                #expect(
                    UPicInteractionTokens.scale(
                        for: kind,
                        platform: platform,
                        isPressed: false,
                        reduceMotion: false
                    ) == 1.0
                )
            }
        }
        #expect(UPicInteractionTokens.macPillScale(isPressed: true, reduceMotion: true) == 1.0)
        #expect(UPicInteractionTokens.macPillScale(isPressed: false, reduceMotion: false) == 1.0)
        #expect(UPicInteractionTokens.macMenuScale(isPressed: true, reduceMotion: true) == 1.0)
        #expect(UPicInteractionTokens.macMenuScale(isPressed: false, reduceMotion: false) == 1.0)
    }

    // MARK: - Timing, Shapes & Hover Roles

    @Test func timingTokensAreAsymmetricAndRestrained() {
        #expect(UPicInteractionTokens.iosPressInDuration == 0.04)
        #expect(UPicInteractionTokens.iosReleaseDuration == 0.20)
        #expect(UPicInteractionTokens.iosReleaseExtraBounce == 0.04)
        #expect(UPicInteractionTokens.iosPressInDuration < UPicInteractionTokens.iosReleaseDuration)

        #expect(UPicInteractionTokens.iosPulseFloorMilliseconds(for: .compactPill) == 80)
        for kind in [
            UPicInteractionSurfaceKind.primaryHero,
            .surfaceTile,
            .surfaceBar,
            .media,
            .listRow,
            .formRow
        ] {
            #expect(UPicInteractionTokens.iosPulseFloorMilliseconds(for: kind) == 90)
        }

        #expect(UPicInteractionTokens.macPressInDuration == 0.035)
        #expect(UPicInteractionTokens.macReleaseDuration == 0.13)
        #expect(UPicInteractionTokens.macPressInDuration < UPicInteractionTokens.macReleaseDuration)
    }

    @Test func hoverEffectAndDefaultShapeMappingMatchPlatformDesignSystem() {
        #expect(UPicInteractionTokens.iosHoverEffectKind(for: .primaryHero) == .lift)
        #expect(UPicInteractionTokens.iosHoverEffectKind(for: .surfaceTile) == .lift)
        #expect(UPicInteractionTokens.iosHoverEffectKind(for: .surfaceBar) == .lift)
        #expect(UPicInteractionTokens.iosHoverEffectKind(for: .media) == .lift)
        #expect(UPicInteractionTokens.iosHoverEffectKind(for: .compactPill) == .highlight)
        #expect(UPicInteractionTokens.iosHoverEffectKind(for: .listRow) == .highlight)
        #expect(UPicInteractionTokens.iosHoverEffectKind(for: .formRow) == .highlight)

        #expect(UPicInteractionTokens.defaultShape(for: .primaryHero, platform: .iOS) == .roundedRectangle(22))
        #expect(UPicInteractionTokens.defaultShape(for: .surfaceTile, platform: .iOS) == .roundedRectangle(18))
        #expect(UPicInteractionTokens.defaultShape(for: .compactPill, platform: .iOS) == .capsule)
        #expect(UPicInteractionTokens.defaultShape(for: .primaryHero, platform: .macOS) == .roundedRectangle(12))
        #expect(UPicInteractionTokens.defaultShape(for: .surfaceTile, platform: .macOS) == .roundedRectangle(10))
        #expect(UPicInteractionTokens.defaultShape(for: .listRow, platform: .macOS) == .roundedRectangle(8))

        #if os(macOS)
        #expect(UPicInteractionTokens.macCardRadius == MacTheme.cardRadius)
        #expect(UPicInteractionTokens.macTileRadius == MacTheme.tileRadius)
        #expect(UPicInteractionTokens.macControlRadius == MacTheme.controlRadius)
        #endif
    }

    // MARK: - Dual-Trigger Press Highlight State Machine

    @Test func fastTapInsideScrollViewSchedulesFullPulseFloorAndHaptic() {
        var state = UPicPressHighlightState()
        let t0 = ContinuousClock.now

        let schedule = state.triggerPulse(
            isEnabled: true,
            pulseFloor: .milliseconds(90),
            emitHaptic: true,
            now: t0
        )

        #expect(schedule == UPicPressHighlightState.PulseSchedule(generation: 1, duration: .milliseconds(90)))
        #expect(state.isPulsing)
        #expect(state.isHighlighted(isEnabled: true))
        #expect(state.hapticRevision == 1)

        state.finishPulse(generation: 1)
        #expect(!state.isPulsing)
        #expect(!state.isHighlighted(isEnabled: true))
    }

    @Test func briefOneFrameHoldBeforeTriggerTopsUpRemainingPulseFloor() {
        var state = UPicPressHighlightState()
        let t0 = ContinuousClock.now

        state.setHeld(true, isEnabled: true, now: t0)
        #expect(state.isHighlighted(isEnabled: true))

        state.setHeld(false, isEnabled: true, now: t0.advanced(by: .milliseconds(10)))
        #expect(!state.isHighlighted(isEnabled: true))

        let schedule = state.triggerPulse(
            isEnabled: true,
            pulseFloor: .milliseconds(90),
            emitHaptic: true,
            now: t0.advanced(by: .milliseconds(12))
        )

        #expect(schedule == UPicPressHighlightState.PulseSchedule(generation: 1, duration: .milliseconds(80)))
        #expect(state.isHighlighted(isEnabled: true))
        #expect(state.hapticRevision == 1)
    }

    @Test func sustainedLongHoldReleasesImmediatelyWhileStillEmittingHaptic() {
        var state = UPicPressHighlightState()
        let t0 = ContinuousClock.now

        state.setHeld(true, isEnabled: true, now: t0)
        #expect(state.isHighlighted(isEnabled: true))

        state.setHeld(false, isEnabled: true, now: t0.advanced(by: .milliseconds(260)))

        let schedule = state.triggerPulse(
            isEnabled: true,
            pulseFloor: .milliseconds(90),
            emitHaptic: true,
            now: t0.advanced(by: .milliseconds(264))
        )

        #expect(schedule == nil)
        #expect(!state.isPulsing)
        #expect(!state.isHighlighted(isEnabled: true))
        #expect(state.hapticRevision == 1)
    }

    @Test func cancelledHoldOutsideButtonClearsHighlightWithoutHapticOrPulse() {
        var state = UPicPressHighlightState()
        let t0 = ContinuousClock.now

        state.setHeld(true, isEnabled: true, now: t0)
        #expect(state.isHighlighted(isEnabled: true))

        state.setHeld(false, isEnabled: true, now: t0.advanced(by: .milliseconds(200)))
        #expect(!state.isHighlighted(isEnabled: true))
        #expect(!state.isPulsing)
        #expect(state.hapticRevision == 0)

        // A later separate fast tap outside the grace window gets the full 90ms pulse.
        let laterTap = state.triggerPulse(
            isEnabled: true,
            pulseFloor: .milliseconds(90),
            emitHaptic: false,
            now: t0.advanced(by: .milliseconds(350))
        )
        #expect(laterTap == UPicPressHighlightState.PulseSchedule(generation: 1, duration: .milliseconds(90)))
        #expect(state.hapticRevision == 0)
    }

    @Test func rapidDoubleTapIgnoresStalePulseGenerationCompletion() {
        var state = UPicPressHighlightState()
        let t0 = ContinuousClock.now

        let first = state.triggerPulse(
            isEnabled: true,
            pulseFloor: .milliseconds(90),
            emitHaptic: true,
            now: t0
        )
        let second = state.triggerPulse(
            isEnabled: true,
            pulseFloor: .milliseconds(90),
            emitHaptic: true,
            now: t0.advanced(by: .milliseconds(40))
        )

        #expect(first?.generation == 1)
        #expect(second?.generation == 2)
        #expect(state.hapticRevision == 2)

        // Stale completion for tap #1 must not cut off tap #2.
        state.finishPulse(generation: 1)
        #expect(state.isPulsing)
        #expect(state.isHighlighted(isEnabled: true))

        state.finishPulse(generation: 2)
        #expect(!state.isPulsing)
        #expect(!state.isHighlighted(isEnabled: true))
    }

    @Test func selfDisablingButtonCompletesTriggeredPulseAndRejectsFurtherTaps() {
        var state = UPicPressHighlightState()
        let t0 = ContinuousClock.now

        state.setHeld(true, isEnabled: true, now: t0)
        let schedule = state.triggerPulse(
            isEnabled: true,
            pulseFloor: .milliseconds(90),
            emitHaptic: true,
            now: t0.advanced(by: .milliseconds(10))
        )
        #expect(schedule != nil)

        // Button synchronously sets `isLoading = true` -> `.disabled(true)` inside action.
        state.handleEnabledChange(false)
        #expect(!state.isHeld)
        #expect(state.isPulsing)
        // Visual acknowledgment still plays out cleanly!
        #expect(state.isHighlighted(isEnabled: false))

        // A second tap while disabled is completely ignored.
        let rejected = state.triggerPulse(
            isEnabled: false,
            pulseFloor: .milliseconds(90),
            emitHaptic: true,
            now: t0.advanced(by: .milliseconds(20))
        )
        #expect(rejected == nil)
        #expect(state.hapticRevision == 1)

        if let generation = schedule?.generation {
            state.finishPulse(generation: generation)
        }
        #expect(!state.isHighlighted(isEnabled: false))
    }

    @Test func disabledButtonNeverHighlightsOrFiresHaptic() {
        var state = UPicPressHighlightState()
        let t0 = ContinuousClock.now

        state.setHeld(true, isEnabled: false, now: t0)
        #expect(!state.isHeld)
        #expect(!state.isHighlighted(isEnabled: false))

        let schedule = state.triggerPulse(
            isEnabled: false,
            pulseFloor: .milliseconds(90),
            emitHaptic: true,
            now: t0
        )
        #expect(schedule == nil)
        #expect(!state.isPulsing)
        #expect(!state.isHighlighted(isEnabled: false))
        #expect(state.hapticRevision == 0)
    }

    @Test func resetOnDisappearClearsActiveStateAndInvalidatesInFlightPulse() {
        var state = UPicPressHighlightState()
        let t0 = ContinuousClock.now

        state.setHeld(true, isEnabled: true, now: t0)
        let schedule = state.triggerPulse(
            isEnabled: true,
            pulseFloor: .milliseconds(90),
            emitHaptic: true,
            now: t0
        )
        #expect(schedule?.generation == 1)

        state.reset()
        #expect(!state.isHeld)
        #expect(!state.isPulsing)
        #expect(!state.isHighlighted(isEnabled: true))

        // Re-triggering after reappear gets a fresh generation > old generation.
        let next = state.triggerPulse(
            isEnabled: true,
            pulseFloor: .milliseconds(90),
            emitHaptic: false,
            now: t0.advanced(by: .milliseconds(200))
        )
        #expect(next?.generation == 3)
        state.finishPulse(generation: 1)
        #expect(state.isPulsing)
    }

    // MARK: - macOS Pointer State Machine

    @Test func macPointerStateSuppressesAndResetsHoverWhenDisabledOrDisappeared() {
        var state = UPicMacPointerState()

        // Hover ignored while disabled.
        state.setHovered(true, isEnabled: false)
        #expect(!state.isHovered)
        #expect(!state.effectiveHovered(isEnabled: false))
        #expect(!state.effectivePressed(true, isEnabled: false))

        // Hover & press active while enabled.
        state.setHovered(true, isEnabled: true)
        #expect(state.effectiveHovered(isEnabled: true))
        #expect(state.effectivePressed(true, isEnabled: true))

        // Disabling while hovered clears stored hover so re-enabling does not leave stale hover.
        state.handleEnabledChange(false)
        #expect(!state.isHovered)
        #expect(!state.effectiveHovered(isEnabled: false))
        #expect(!state.effectiveHovered(isEnabled: true))

        // Disappearing while hovered resets cleanly.
        state.setHovered(true, isEnabled: true)
        #expect(state.effectiveHovered(isEnabled: true))
        state.reset()
        #expect(!state.isHovered)
        #expect(!state.effectiveHovered(isEnabled: true))
    }

    // MARK: - Cross-Platform Haptic & macOS Style Rendering Smoke Tests

    @Test @MainActor func imperativeHapticsAndViewModifierAreSafeOnCurrentPlatform() {
        for haptic in UPicHaptic.allCases {
            UPicImperativeHaptics.play(haptic)
        }
        let view = Text("Test")
            .upicSensoryFeedback(.success, trigger: 1)
            .upicSensoryFeedback(trigger: true) { oldValue, newValue in
                (!oldValue && newValue) ? .success : .none
            }
        _ = view
    }

    #if os(macOS)
    @Test @MainActor func macButtonStylesPreserveIntrinsicLayoutSize() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let baseline = NSHostingView(
            rootView: Text("Upload")
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        )
        let baselineSize = baseline.fittingSize

        let cardHost = NSHostingView(
            rootView: Button {} label: {
                Text("Upload")
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            .buttonStyle(MacCardButtonStyle(.surfaceTile))
        )
        let rowHost = NSHostingView(
            rootView: Button {} label: {
                Text("Upload")
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            .buttonStyle(MacRowButtonStyle(isSelected: true))
        )
        let pillHost = NSHostingView(
            rootView: Button {} label: {
                Text("Upload")
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            .buttonStyle(MacPillButtonStyle(hoverTint: .blue))
        )
        let menuHost = NSHostingView(
            rootView: Button {} label: {
                Text("Upload")
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            .buttonStyle(MacMenuPressStyle())
        )
        let iconHost = NSHostingView(
            rootView: Button {} label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(MacIconButtonStyle(cornerRadius: 6, minSize: 28))
        )

        #expect(abs(cardHost.fittingSize.width - baselineSize.width) < 0.5)
        #expect(abs(cardHost.fittingSize.height - baselineSize.height) < 0.5)
        #expect(abs(rowHost.fittingSize.width - baselineSize.width) < 0.5)
        #expect(abs(rowHost.fittingSize.height - baselineSize.height) < 0.5)
        #expect(abs(pillHost.fittingSize.width - baselineSize.width) < 0.5)
        #expect(abs(pillHost.fittingSize.height - baselineSize.height) < 0.5)
        #expect(abs(menuHost.fittingSize.width - baselineSize.width) < 0.5)
        #expect(abs(menuHost.fittingSize.height - baselineSize.height) < 0.5)
        #expect(iconHost.fittingSize.width >= 28)
        #expect(iconHost.fittingSize.height >= 28)
    }
    #endif

    // MARK: - iOS 26 DYLD Binary Compatibility Guard

    @Test func upicUIAvoidsDirectHoverEffectOverloadThatHardLinksIOS27WitnessTable() throws {
        // Xcode 27 SDK marks both `View.hoverEffect(_: HoverEffect)` and
        // `View.hoverEffect(_: HoverEffect, isEnabled: Bool)` as `@_disfavoredOverload`
        // so direct `.hoverEffect(...)` calls resolve to `some CustomHoverEffect` and
        // hard-link the iOS 27-only witness table `_$s7SwiftUI11HoverEffectVAA06CustomcD0AAWP`,
        // causing an instant DYLD launch crash on iOS 26.x.
        let upicUIDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // UPicUITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // UPicKit
            .appendingPathComponent("Sources/UPicUI", isDirectory: true)

        let enumerator = try #require(
            FileManager.default.enumerator(
                at: upicUIDir,
                includingPropertiesForKeys: nil
            )
        )

        var offendingLines: [String] = []
        var sawSafeDisambiguator = false

        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            for (index, rawLine) in contents.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let codeOnly = rawLine.components(separatedBy: "//").first ?? ""
                if codeOnly.contains(".hoverEffect(") {
                    offendingLines.append("\(fileURL.lastPathComponent):\(index + 1): \(rawLine.trimmingCharacters(in: .whitespaces))")
                }
                if fileURL.lastPathComponent == "InteractionFeedback.swift",
                   codeOnly.contains("upicApplyLegacyHoverEffect(effect, using: content.hoverEffect)") {
                    sawSafeDisambiguator = true
                }
            }
        }

        #expect(offendingLines.isEmpty, "Direct `.hoverEffect(` calls crash iOS 26.x on launch under Xcode 27 SDK: \(offendingLines)")
        #expect(sawSafeDisambiguator, "Expected InteractionFeedback.swift to disambiguate View.hoverEffect(_: HoverEffect) via upicApplyLegacyHoverEffect")
    }
}
