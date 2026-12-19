//
//  SafetyToggleTests.swift
//  VimActionTests
//

import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
import VimEngine
@testable import VimAction

@MainActor
struct SafetyToggleTests {
    @Test("Toggle off: every key passes through + Insert reset at the moment of off")
    func interceptionOffPassesThroughAndResets() throws {
        try withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)
            _ = controller.handleKeyDown(try keyDown(kVK_Escape))
            #expect(controller.mode == .normal)

            controller.isInterceptionEnabled = false
            #expect(controller.mode == .insert)

            // Esc and Space, which Normal would have swallowed, all pass through and the mode is unchanged.
            #expect(controller.handleKeyDown(try keyDown(kVK_Escape)) != nil)
            #expect(controller.handleKeyDown(try keyDown(kVK_Space)) != nil)
            #expect(controller.mode == .insert)
        }
    }

    @Test("Toggle off→on: restarts from Insert + the engine works normally")
    func interceptionBackOnRestartsFromInsert() throws {
        try withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)
            _ = controller.handleKeyDown(try keyDown(kVK_Escape))  // enter Normal
            controller.isInterceptionEnabled = false
            controller.isInterceptionEnabled = true
            #expect(controller.mode == .insert)

            // The engine is alive — Esc is swallowed + transition to Normal.
            #expect(controller.handleKeyDown(try keyDown(kVK_Escape)) == nil)
            #expect(controller.mode == .normal)
        }
    }

    @Test("Escape option off (loaded at init): Cmd+Space in Normal is swallowed + Normal kept")
    func escapeOptionOffLoadedAtInit() throws {
        try withTemporaryDefaults { defaults in
            defaults.set(false, forKey: PreferenceKeys.normalModeEscapeEnabled)
            let controller = EventTapController(defaults: defaults)
            _ = controller.handleKeyDown(try keyDown(kVK_Escape))
            #expect(controller.mode == .normal)

            // An unmapped modifier combo always passes through regardless of the escape option
            // (protects system shortcuts) — the option only controls the Insert transition. Off:
            // pass through, stay in Normal.
            #expect(controller.handleKeyDown(try keyDown(kVK_Space, [.maskCommand])) != nil)
            #expect(controller.mode == .normal)
        }
    }

    @Test("Changing the escape option: Insert reset + new setting applied + persisted")
    func escapeOptionChangeResetsAppliesAndPersists() throws {
        try withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)
            _ = controller.handleKeyDown(try keyDown(kVK_Escape))
            #expect(controller.mode == .normal)

            controller.isNormalModeEscapeEnabled = false
            #expect(controller.mode == .insert)
            // Presence check first — `bool(forKey:)` returns false for an unset key too, so without
            // it the test passes even with persistence deleted entirely.
            #expect(defaults.object(forKey: PreferenceKeys.normalModeEscapeEnabled) != nil)
            #expect(defaults.bool(forKey: PreferenceKeys.normalModeEscapeEnabled) == false)

            _ = controller.handleKeyDown(try keyDown(kVK_Escape))
            // Confirms the injected escape-off applies — the combo passes through but Normal is
            // kept (no Insert transition).
            #expect(controller.handleKeyDown(try keyDown(kVK_Space, [.maskCommand])) != nil)
            #expect(controller.mode == .normal)
        }
    }

    @Test("Toggle persistence: didSet saves → a new controller loads it at init")
    func togglePersistsAcrossControllers() throws {
        try withTemporaryDefaults { defaults in
            let first = EventTapController(defaults: defaults)
            #expect(first.isInterceptionEnabled)  // unset key → on by default

            first.isInterceptionEnabled = false
            #expect(defaults.object(forKey: PreferenceKeys.interceptionEnabled) != nil)
            #expect(defaults.bool(forKey: PreferenceKeys.interceptionEnabled) == false)

            let second = EventTapController(defaults: defaults)
            #expect(second.isInterceptionEnabled == false)
        }
    }
}

/// Derivation of the Settings "Event Tap" row — status is private(set), so the controller cannot
/// produce .running; the pure function is called directly to cover every branch.
struct EventTapStatusTextTests {
    @Test(".running: Running when interception is on, Disabled when off")
    func runningDerivesFromInterceptionToggle() {
        #expect(eventTapStatusText(status: .running, interceptionEnabled: true) == "Running")
        #expect(eventTapStatusText(status: .running, interceptionEnabled: false) == "Disabled")
    }

    @Test(".secureInput: Secure Input when interception is on, Disabled when off — off wins")
    func secureInputDerivesFromInterceptionToggle() {
        #expect(
            eventTapStatusText(status: .secureInput, interceptionEnabled: true) == "Secure Input")
        #expect(
            eventTapStatusText(status: .secureInput, interceptionEnabled: false) == "Disabled")
    }

    @Test("Broken and not-installed states show their own text regardless of the toggle")
    func nonRunningIgnoresToggle() {
        for enabled in [true, false] {
            #expect(
                eventTapStatusText(status: .waitingForPermission, interceptionEnabled: enabled)
                    == "Waiting for Permission")
            #expect(eventTapStatusText(status: .failed, interceptionEnabled: enabled) == "Failed")
            #expect(eventTapStatusText(status: .stopped, interceptionEnabled: enabled) == "Stopped")
        }
    }
}
