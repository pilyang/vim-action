import Testing
import VimEngine

@testable import VimActionConfig

/// Motions not exposed in the config vocabulary — the two append-only motions follow their base motion.
private let appendOnlyMotions: [Motion] = [.charRightForAppend, .lineEndForAppend]

/// A snapshot of the whole vocabulary. Renaming breaks user files, so the list itself is the contract.
@Test("motion name list snapshot")
func motionNameSnapshot() {
    #expect(
        MotionVocabulary.byName.keys.sorted() == [
            "char_left",
            "char_right",
            "document_end",
            "document_start",
            "line_down",
            "line_end",
            "line_first_non_blank",
            "line_start",
            "line_up",
            "word_backward",
            "word_end_forward",
            "word_forward",
        ]
    )
}

/// When a case is added, this forces a decision: give it a name, or exclude it explicitly like append.
@Test("every motion except the two append ones is in the vocabulary")
func vocabularyCoversEveryNonAppendMotion() {
    #expect(MotionVocabulary.byName.count == Motion.allCases.count - appendOnlyMotions.count)
}

@Test("name round trip", arguments: Motion.allCases)
func nameRoundTrip(_ motion: Motion) {
    guard let name = MotionVocabulary.name(for: motion) else {
        #expect(appendOnlyMotions.contains(motion), "only the two append-only motions may lack a name")
        return
    }
    #expect(MotionVocabulary.byName[name] == motion)
}

@Test("append-only motions are not exposed in the vocabulary", arguments: appendOnlyMotions)
func appendMotionsAreNotInVocabulary(_ motion: Motion) {
    #expect(MotionVocabulary.name(for: motion) == nil)
}

@Test("append names are unknown motion names")
func appendMotionNamesAreUnknown() {
    #expect(MotionVocabulary.byName["char_right_for_append"] == nil)
    #expect(MotionVocabulary.byName["line_end_for_append"] == nil)
}

/// The single point for override lookup — a/A inherit the overrides of `char_right`/`line_end` as is.
@Test("append-only motions inherit the base motion's override")
func appendMotionsInheritBaseOverride() {
    #expect(MotionVocabulary.overrideKey(for: .charRightForAppend) == .charRight)
    #expect(MotionVocabulary.overrideKey(for: .lineEndForAppend) == .lineEnd)
}

@Test("every other motion is its own lookup key", arguments: Motion.allCases)
func nonAppendMotionsAreTheirOwnOverrideKey(_ motion: Motion) {
    guard !appendOnlyMotions.contains(motion) else { return }
    #expect(MotionVocabulary.overrideKey(for: motion) == motion)
}

@Test("all names are lowercase snake_case")
func namesAreLowercaseSnakeCase() {
    for name in MotionVocabulary.byName.keys {
        #expect(name.allSatisfy { $0.isLowercase || $0 == "_" }, "\(name) is not lowercase snake_case")
    }
}
