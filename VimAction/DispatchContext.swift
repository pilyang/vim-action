//
//  DispatchContext.swift
//  VimAction
//

import Foundation
import VimActionConfig

/// **A snapshot of the context at the moment of key input**, carried to the execution sink —
/// element family, target app pid, frontmost app profile, effective strategy.
///
/// The callback (main) reads it from the caches and passes it as a value: if the post queue read
/// the caches later, focus or the frontmost app might have moved in between (same rule as the
/// family contract of `KeyboardAdapter.execute`). Another point is that the sink signature
/// (2 arguments) stays the same as fields grow — existing test closures do not break.
nonisolated struct DispatchContext: Equatable, Sendable {
    var family: ElementFamily = .textArea
    /// Target app of the dispatch path's AX reads. **The rule is to carry only the pid** — the post
    /// queue builds the `AXUIElement` on the queue from this value, so no non-`Sendable` value
    /// crosses isolation (`20260802_ax-reads-off-main-50ms-timeout.md`).
    ///
    /// Its source being `FocusedElementResolver` is also part of the contract: it must match the
    /// owner of what the reader targets (the focused element), so `family` and the pid never point
    /// at different apps.
    var processID: pid_t?
    /// How the AX write observation log identifies the app — carried on the one summary line of
    /// `AXWriteEffects`. The `.illegalArgument` frequency is the data for re-examining promotion to
    /// reporting, and without knowing which app rejected it, it becomes a number of no use
    /// anywhere (`20260813_ax-write-failure-whitelist-no-fallback-axes.md`).
    ///
    /// The source is `FrontmostAppGate`, and it is **the same value as the profile lookup** — the
    /// callback reads it once and carries it on both. Having a different source from `processID`
    /// (the owner of the focused element) is per the contract: this value is not a read or write
    /// target but a log label.
    var bundleID: String?
    var profile: ResolvedProfile = .empty
    /// The strategy this execution **actually** takes — the declared strategy (`profile.strategy`)
    /// and the probe verdict folded by the callback; `.auto` never arrives here
    /// (`effectiveStrategy(_:verdict:)`).
    ///
    /// Being a field separate from the profile is part of the contract: overwriting
    /// `profile.strategy` with the folded value would make that snapshot's profile no longer what
    /// the user wrote, and the observation that tells auto-derived failures apart from an explicit
    /// `accessibility` (the strategy source label) would lose its material.
    var effectiveStrategy: ProfileStrategy = .keyboard
}
