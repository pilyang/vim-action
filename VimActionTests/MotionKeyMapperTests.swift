//
//  MotionKeyMapperTests.swift
//  VimActionTests
//

import Carbon.HIToolbox
import CoreGraphics
import Testing
import VimEngine
@testable import VimAction

/// One row of the `MotionKeyMapper` mapping table.
/// **This fixture is the contract** — when the table changes, this changes first.
struct MotionMappingFixture: Sendable, CustomTestStringConvertible {
    var motion: Motion
    var expected: [KeyStroke]

    init(_ motion: Motion, _ expected: [KeyStroke]) {
        self.motion = motion
        self.expected = expected
    }

    var testDescription: String { "\(motion)" }
}

/// The whole mapping table (including two 3-stroke combinations). Arrow keycodes are fixed values independent of the layout,
/// so no QWERTY condition is needed.
let motionMappingFixtures: [MotionMappingFixture] = [
    .init(.charLeft, [KeyStroke(kVK_LeftArrow)]),
    .init(.charRight, [KeyStroke(kVK_RightArrow)]),
    .init(.lineUp, [KeyStroke(kVK_UpArrow)]),
    .init(.lineDown, [KeyStroke(kVK_DownArrow)]),
    // 3-stroke combination — macOS has no "start of next word", so it goes past the word end and returns to the start.
    .init(
        .wordForward,
        [
            KeyStroke(kVK_RightArrow, [.maskAlternate]),
            KeyStroke(kVK_RightArrow, [.maskAlternate]),
            KeyStroke(kVK_LeftArrow, [.maskAlternate]),
        ]),
    .init(.wordBackward, [KeyStroke(kVK_LeftArrow, [.maskAlternate])]),
    .init(.wordEndForward, [KeyStroke(kVK_RightArrow, [.maskAlternate])]),
    .init(.lineStart, [KeyStroke(kVK_LeftArrow, [.maskCommand])]),
    // 3-stroke combination — macOS has no notion of first non-blank, so it goes from the line start to the end of the first word
    // and back to its start. Covers both ^ and I (the engine emits the same motion).
    .init(
        .lineFirstNonBlank,
        [
            KeyStroke(kVK_LeftArrow, [.maskCommand]),
            KeyStroke(kVK_RightArrow, [.maskAlternate]),
            KeyStroke(kVK_LeftArrow, [.maskAlternate]),
        ]),
    .init(.lineEnd, [KeyStroke(kVK_RightArrow, [.maskCommand])]),
    .init(.documentStart, [KeyStroke(kVK_UpArrow, [.maskCommand])]),
    .init(.documentEnd, [KeyStroke(kVK_DownArrow, [.maskCommand])]),
    // In the caret model the distinction from l and $ disappears naturally — the case is kept for the AX adapter.
    .init(.charRightForAppend, [KeyStroke(kVK_RightArrow)]),
    .init(.lineEndForAppend, [KeyStroke(kVK_RightArrow, [.maskCommand])]),
]

struct MotionKeyMapperTests {
    @Test("Mapping table golden — motions become keystrokes per the contract", arguments: motionMappingFixtures)
    func mapsMotionAsContracted(_ fixture: MotionMappingFixture) {
        #expect(MotionKeyMapper.keyStrokes(for: fixture.motion) == fixture.expected, "\(fixture.motion)")
    }

    /// The mapper's switch covers every case by compiler enforcement, so here we guard that the **fixture side**
    /// does not fall behind — when Motion gains a case, the mapper shows it as a compile error,
    /// and the golden table through the `allCases` comparison.
    @Test("The mapping table covers every Motion case without duplicates")
    func goldenTableCoversEveryMotion() {
        let covered = Set(motionMappingFixtures.map(\.motion))
        #expect(covered == Set(Motion.allCases))
        #expect(covered.count == motionMappingFixtures.count)
    }

    /// A motion always maps to an executable form — an empty array means "silently do nothing",
    /// indistinguishable from an unsupported skip.
    @Test("No motion maps to an empty sequence", arguments: motionMappingFixtures)
    func neverMapsToEmptySequence(_ fixture: MotionMappingFixture) {
        #expect(MotionKeyMapper.keyStrokes(for: fixture.motion)?.isEmpty == false)
    }
}
