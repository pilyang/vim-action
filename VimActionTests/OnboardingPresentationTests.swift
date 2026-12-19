//
//  OnboardingPresentationTests.swift
//  VimActionTests
//

import Foundation
import Testing

@testable import VimAction

@MainActor
struct OnboardingPresentationTests {
    @Test("Not trusted + never shown: show")
    func untrustedFirstLaunchPresents() {
        withTemporaryDefaults { defaults in
            #expect(shouldPresentOnboarding(isTrusted: false, defaults: defaults))
        }
    }

    /// **This case pins the check down** — `defaults.bool` returns false even for an unset
    /// key, so checking the value cannot tell "recorded as false" from "unset", and the
    /// window would appear on every launch.
    @Test("Not trusted + flag recorded as false: don't show (checked by key presence, not value)")
    func untrustedWithFalseFlagDoesNotPresent() {
        withTemporaryDefaults { defaults in
            defaults.set(false, forKey: PreferenceKeys.didShowOnboarding)
            #expect(!shouldPresentOnboarding(isTrusted: false, defaults: defaults))
        }
    }

    @Test("Not trusted + already shown: don't show")
    func untrustedAlreadyShownDoesNotPresent() {
        withTemporaryDefaults { defaults in
            defaults.set(true, forKey: PreferenceKeys.didShowOnboarding)
            #expect(!shouldPresentOnboarding(isTrusted: false, defaults: defaults))
        }
    }

    @Test("Already trusted: don't show, even on first launch")
    func trustedNeverPresents() {
        withTemporaryDefaults { defaults in
            #expect(!shouldPresentOnboarding(isTrusted: true, defaults: defaults))
        }
    }
}
