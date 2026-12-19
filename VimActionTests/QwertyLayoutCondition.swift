//
//  QwertyLayoutCondition.swift
//  VimActionTests
//

import Carbon.HIToolbox

/// QWERTY-family layout IDs for which the fixtures' keycode↔character pairs hold.
/// Unicode Hex Input has the same character arrangement as US (hex input is for option combinations only).
let qwertyLayoutIDs: Set<String> = [
    "com.apple.keylayout.ABC",
    "com.apple.keylayout.US",
    "com.apple.keylayout.UnicodeHexInput",
]

/// Whether the current ASCII-capable layout is QWERTY-family — the run condition for QWERTY-dependent fixtures.
/// The TIS API requires the main thread, so it is pinned to `@MainActor`.
@MainActor
func isQwertyLayout() -> Bool {
    guard
        let inputSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?
            .takeRetainedValue(),
        let sourceIDRef = TISGetInputSourceProperty(inputSource, kTISPropertyInputSourceID)
    else { return false }
    let sourceID = Unmanaged<CFString>.fromOpaque(sourceIDRef).takeUnretainedValue() as String
    return qwertyLayoutIDs.contains(sourceID)
}
