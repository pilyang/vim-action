//
//  FrontmostAppGateTests.swift
//  VimActionTests
//

import Foundation
import Testing
@testable import VimAction

/// The check now reads the `apps` map of `config.yaml` — tests inject the set directly.
private let ghosttyOnly: Set<String> = ["com.mitchellh.ghostty"]

/// Self — injected instead of using `Bundle.main` (TEST_HOST is the app process, so it would depend on the machine).
private let selfID = "dev.pilyang.VimAction"

/// An isolated `NotificationCenter` is injected to avoid the live `NSWorkspace` subscription — if the real
/// frontmost app (= the terminal running the tests) leaked into the check, failures would depend on machine
/// state. The seed default is inert (nil), so omitting the pid reads no machine state — here we put in values to assert on.
@MainActor
private func makeGate(
    frontmost: String?, frontmostPID: pid_t? = nil, disabled: Set<String> = ghosttyOnly
) -> FrontmostAppGate {
    FrontmostAppGate(
        notificationCenter: NotificationCenter(), frontmostBundleID: frontmost,
        frontmostProcessID: frontmostPID, disabledBundleIDs: disabled, selfBundleID: selfID)
}

@MainActor
struct FrontmostAppGateTests {
    @Test("Only apps in the disable list are gated")
    func onlyDisabledBundleIDsMatch() {
        #expect(FrontmostAppGate.isDisabled("com.mitchellh.ghostty", disabledBundleIDs: ghosttyOnly))
        #expect(!FrontmostAppGate.isDisabled("com.apple.TextEdit", disabledBundleIDs: ghosttyOnly))
        // No spreading to partial matches — exact matches only.
        #expect(
            !FrontmostAppGate.isDisabled(
                "com.mitchellh.ghostty.helper", disabledBundleIDs: ghosttyOnly))
    }

    /// An unknown frontmost app **passes through** — the gate steps in only when it is certainly a disabled app.
    /// (Otherwise interception would silently die whenever the frontmost app cannot be read.)
    @Test("No bundleID is not gated")
    func unknownFrontmostAppPassesThrough() {
        #expect(!FrontmostAppGate.isDisabled(nil, disabledBundleIDs: ghosttyOnly))
        #expect(!makeGate(frontmost: nil).isFrontmostAppDisabled)
    }

    /// Before the config loads (default), the gate is empty — no app is gated.
    @Test("The default disable set (empty) lets every app through")
    func emptyDefaultSetPassesEverything() {
        #expect(!makeGate(frontmost: "com.mitchellh.ghostty", disabled: []).isFrontmostAppDisabled)
    }

    /// Why the seed is needed: as an LSUIElement app, launching does not change the frontmost app — if the app
    /// starts while a disabled app is frontmost, no notification arrives until the next app switch.
    @Test("The init seed takes effect on the check immediately")
    func seedAppliesImmediately() {
        #expect(makeGate(frontmost: "com.mitchellh.ghostty").isFrontmostAppDisabled)
        #expect(!makeGate(frontmost: "com.apple.TextEdit").isFrontmostAppDisabled)
    }

    @Test("update switches the gate both ways")
    func updateFlipsGateBothWays() {
        let gate = makeGate(frontmost: "com.apple.TextEdit")

        gate.update(bundleID: "com.mitchellh.ghostty")
        #expect(gate.frontmostBundleID == "com.mitchellh.ghostty")
        #expect(gate.isFrontmostAppDisabled)

        gate.update(bundleID: "com.apple.TextEdit")
        #expect(!gate.isFrontmostAppDisabled)
    }

    /// The reload path — the gate flips immediately when only the disable set changes while the frontmost app stays.
    /// (The contract that editing config.yaml → Reload Config takes effect without an app switch.)
    @Test("Updating the disable set flips the gate without an app switch")
    func updatingDisabledSetFlipsGateInPlace() {
        let gate = makeGate(frontmost: "com.apple.TextEdit", disabled: [])
        #expect(!gate.isFrontmostAppDisabled)

        gate.update(disabledBundleIDs: ["com.apple.TextEdit"])
        #expect(gate.isFrontmostAppDisabled)

        gate.update(disabledBundleIDs: [])
        #expect(!gate.isFrontmostAppDisabled)
    }
}

/// The "last non-self app" cache the menu bar conveniences aim at. Opening the menu can itself make VimAction
/// frontmost, so the frontmost cache cannot point at the target app.
@MainActor
struct FrontmostAppNonSelfCacheTests {
    @Test("nil and self keep the previous pair; only other apps change the cache")
    func nonSelfDerivation() {
        func derive(
            _ bundleID: String?, _ processID: pid_t?, _ selfBundleID: String?,
            _ previous: (bundleID: String?, processID: pid_t?)
        ) -> (bundleID: String?, processID: pid_t?) {
            FrontmostAppGate.nonSelfTarget(
                bundleID: bundleID, processID: processID, selfBundleID: selfBundleID,
                previous: previous)
        }
        let old: (bundleID: String?, processID: pid_t?) = ("com.slack.old", 100)
        #expect(derive("com.apple.TextEdit", 7, selfID, old) == ("com.apple.TextEdit", 7))
        // It means "unknown right now", not "the target is gone" — clearing it would make the menu lose its target.
        #expect(derive(nil, nil, selfID, old) == old)
        #expect(derive(selfID, 55, selfID, old) == old)
        #expect(derive(selfID, 55, selfID, (nil, nil)) == (nil, nil))
        // Where selfBundleID cannot be read there is no way to filter self out, so everything is a target.
        #expect(derive(selfID, 55, nil, (nil, nil)) == (selfID, 55))
        // Relaunch of the same bundle — the bundle is unchanged but the pid takes a new value (why the pair is updated).
        #expect(derive("com.slack.old", 200, selfID, old) == ("com.slack.old", 200))
    }

    /// The key regression guard of this PR — keeps the `NSApp.activate` of a menu click or a reload failure alert
    /// from wiping the target app info. The pid is kept as part of the same pair — the menu's "Strategy:" line
    /// looks up the verdict with this pid.
    @Test("Activating self does not overwrite the non-self cache")
    func selfActivationKeepsTarget() {
        let gate = makeGate(frontmost: "com.apple.TextEdit")
        gate.update(bundleID: "com.apple.TextEdit", processID: 7)

        gate.update(bundleID: selfID, processID: 99)
        #expect(gate.frontmostBundleID == selfID, "the frontmost cache truthfully holds self")
        #expect(gate.lastNonSelfBundleID == "com.apple.TextEdit")
        #expect(gate.lastNonSelfProcessID == 7, "if self's pid overwrote the verdict lookup key, the display would be wrong")

        gate.update(bundleID: "com.apple.TextEdit", processID: 7)
        #expect(gate.lastNonSelfBundleID == "com.apple.TextEdit")
        #expect(gate.lastNonSelfProcessID == 7)
    }

    /// A relaunch of the same bundle ID (new pid) is no change by the frontmost cache, so the dedupe guard stops it —
    /// which is why the pair update comes **before** the guard. Filtered together, the menu's verdict lookup would keep a dead pid.
    @Test("A new pid of the same bundle updates the non-self pair")
    func sameBundleNewProcessIDUpdatesPair() {
        let gate = makeGate(frontmost: nil)
        gate.update(bundleID: "com.apple.TextEdit", processID: 7)
        #expect(gate.lastNonSelfProcessID == 7)

        gate.update(bundleID: "com.apple.TextEdit", processID: 8)
        #expect(gate.lastNonSelfProcessID == 8, "the relaunched app's pid must be picked up")
        #expect(gate.lastNonSelfBundleID == "com.apple.TextEdit")
    }

    @Test("An unknown frontmost app (nil) does not clear the non-self cache")
    func unknownFrontmostKeepsTarget() {
        let gate = makeGate(frontmost: "com.apple.TextEdit")

        gate.update(bundleID: nil)
        #expect(gate.lastNonSelfBundleID == "com.apple.TextEdit")
    }

    @Test("The init seed reaches the non-self cache — a self seed leaves it empty")
    func seedFillsCache() {
        #expect(makeGate(frontmost: "com.apple.TextEdit").lastNonSelfBundleID == "com.apple.TextEdit")
        #expect(makeGate(frontmost: selfID).lastNonSelfBundleID == nil)
        #expect(makeGate(frontmost: nil).lastNonSelfBundleID == nil)
    }

    /// The seed is a pair too — if a seed without an injected pid were filled with the real frontmost app's pid,
    /// it would make a machine-dependent mismatched pair "injected bundle + terminal pid" (the kind the file header forbids).
    @Test("Seed pair — only an injected pid is carried; without one it stays empty")
    func seedPairsBundleWithInjectedPID() {
        let seeded = makeGate(frontmost: "com.apple.TextEdit", frontmostPID: 7)
        #expect(seeded.lastNonSelfBundleID == "com.apple.TextEdit")
        #expect(seeded.lastNonSelfProcessID == 7)

        #expect(
            makeGate(frontmost: "com.apple.TextEdit").lastNonSelfProcessID == nil,
            "a seed without an injected pid must not read the machine's frontmost pid")
        #expect(makeGate(frontmost: selfID, frontmostPID: 55).lastNonSelfProcessID == nil)
    }

    /// Even with the pair update **before** the dedupe guard, a repeated notification does not skew the cache —
    /// the derivation is idempotent and the equality check filters out reassignment (including @Observable firing).
    @Test("Re-notifying the same value does not skew the cache")
    func repeatedNotificationsAreIdempotent() {
        let gate = makeGate(frontmost: "com.apple.TextEdit")

        gate.update(bundleID: selfID)
        gate.update(bundleID: selfID)
        #expect(gate.lastNonSelfBundleID == "com.apple.TextEdit")

        gate.update(bundleID: "com.apple.Safari", processID: 9)
        gate.update(bundleID: "com.apple.Safari", processID: 9)
        #expect(gate.lastNonSelfBundleID == "com.apple.Safari")
        #expect(gate.lastNonSelfProcessID == 9)
    }

    /// The cache is for the menu only — if it leaked into the check, disable would follow you to another app.
    @Test("The non-self cache is not used for the gate check")
    func cacheDoesNotLeakIntoGate() {
        let gate = makeGate(frontmost: "com.mitchellh.ghostty")
        #expect(gate.isFrontmostAppDisabled)

        gate.update(bundleID: selfID)
        #expect(gate.lastNonSelfBundleID == "com.mitchellh.ghostty")
        #expect(!gate.isFrontmostAppDisabled, "the check looks only at the frontmost app (self)")
    }

    /// Pins the spot where the display axis and the check axis **diverge at the same moment** — the instant
    /// VimAction becomes frontmost because the menu bar icon was clicked. If the display followed the check axis,
    /// the indicator would vanish then and disagree with the menu's 'Disable for This App' checkmark.
    @Test("Even with self frontmost, the display axis keeps the target app's disable")
    func targetAxisHoldsWhileGateAxisReleases() {
        let gate = makeGate(frontmost: "com.mitchellh.ghostty")
        #expect(gate.isTargetAppDisabled)

        gate.update(bundleID: selfID)
        #expect(gate.isTargetAppDisabled, "the display looks at the non-self cache (= the target app)")
        #expect(!gate.isFrontmostAppDisabled, "the check looks at the frontmost app (self)")

        // Actually moving to another app releases both.
        gate.update(bundleID: "com.apple.TextEdit")
        #expect(!gate.isTargetAppDisabled)
        #expect(!gate.isFrontmostAppDisabled)
    }

    /// With the target app unknown nothing is shown — the pure check's nil pass-through rule holds for the display axis too.
    @Test("An unknown target app is not gated on the display axis either")
    func unknownTargetIsNotDisabled() {
        #expect(!makeGate(frontmost: nil).isTargetAppDisabled)
        #expect(!makeGate(frontmost: selfID).isTargetAppDisabled)
    }
}
