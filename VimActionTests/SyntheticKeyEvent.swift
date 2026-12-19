//
//  SyntheticKeyEvent.swift
//  VimActionTests
//

import CoreGraphics
import Testing

/// Synthetic keyDown using only layout-invariant special keys — drives the tap path without
/// depending on QWERTY. Shared by tests that drive the controller (safety mechanisms, marker,
/// failure burst). `KeyTranslatorTests` and `EventTapDecisionTests` still build their own,
/// because their fixtures handle `CGKeyCode`, keyUp and flagsChanged directly — moving them
/// over would need a wider signature.
///
/// Assigning `flags` **every time** is the point: an event created with
/// `keyboardEventSource: nil` does not default to empty flags but **inherits the real modifier
/// state at the moment it runs**. Left alone, a test run while the developer holds
/// Ctrl/Cmd/Opt makes the engine see `Ctrl-Esc` instead of `Esc` (the engine compares the
/// whole `Key`, modifiers included), and mode assertions break depending on machine state.
func keyDown(_ virtualKey: Int, _ flags: CGEventFlags = []) throws -> CGEvent {
    let event = try #require(
        CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(virtualKey), keyDown: true))
    event.flags = flags
    return event
}
