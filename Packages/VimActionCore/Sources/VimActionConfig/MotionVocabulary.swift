import VimEngine

/// The motion name vocabulary of profile `motions:`.
///
/// Names are lowercase snake_case derived from `Motion` cases, and they are **an explicit table, not an automatic conversion** —
/// when a case is added, the compiler stops here and forces a decision on "should this motion be exposed to the user?".
enum MotionVocabulary {
    /// The name exposed in the config vocabulary. nil for the two append-only motions, which are not exposed.
    static func name(for motion: Motion) -> String? {
        switch motion {
        case .charLeft: "char_left"
        case .charRight: "char_right"
        case .lineUp: "line_up"
        case .lineDown: "line_down"
        case .wordForward: "word_forward"
        case .wordBackward: "word_backward"
        case .wordEndForward: "word_end_forward"
        case .lineStart: "line_start"
        case .lineFirstNonBlank: "line_first_non_blank"
        case .lineEnd: "line_end"
        case .documentStart: "document_start"
        case .documentEnd: "document_end"
        // The a/A-only cases are not a user-tunable axis but a way for the adapter to tell line-end semantics apart.
        // They inherit the base motion override through `overrideKey(for:)`.
        case .charRightForAppend, .lineEndForAppend: nil
        }
    }

    /// Name → motion reverse lookup. A name not here is an unknown motion name (warn + ignore).
    static let byName: [String: Motion] = Motion.allCases.reduce(into: [:]) { table, motion in
        if let name = name(for: motion) { table[name] = motion }
    }

    /// The key used to look up an override. Append-only motions inherit the override or disable of their base motion —
    /// from the user's point of view, the line end of `$` and of `A` is the same concept.
    static func overrideKey(for motion: Motion) -> Motion {
        switch motion {
        case .charRightForAppend: .charRight
        case .lineEndForAppend: .lineEnd
        default: motion
        }
    }
}
