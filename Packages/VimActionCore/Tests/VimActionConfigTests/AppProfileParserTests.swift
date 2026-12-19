import Testing
import VimEngine

@testable import VimActionConfig

private let profileFile = "profiles/com.example.app.yaml"

private func w(_ path: String, _ kind: ConfigWarning.Kind) -> ConfigWarning {
    warning(path, kind, file: profileFile)
}

/// The parse result of one profile file. A nil `profile` expects a whole-file failure.
struct AppProfileFixture: Sendable, CustomTestStringConvertible {
    let name: String
    let yaml: String
    let profile: AppProfile?
    let warnings: [ConfigWarning]

    var testDescription: String { name }
}

private func fixture(
    _ name: String,
    _ yaml: String,
    _ profile: AppProfile = AppProfile(),
    warnings: [ConfigWarning] = []
) -> AppProfileFixture {
    AppProfileFixture(name: name, yaml: yaml, profile: profile, warnings: warnings)
}

let appProfileFixtures: [AppProfileFixture] = [
    fixture(
        "valid — all six fields",
        """
        name: Notion
        strategy: accessibility
        keyboard_family: force_text
        scroll:
          half_page_lines: 20
          full_page_lines: 40
        motions:
          document_end: [cmd-down]
          document_start: disabled
        actions:
          open_line: disabled
        """,
        AppProfile(
            name: "Notion",
            strategy: .accessibility,
            keyboardFamily: .forceText,
            halfPageLines: 20,
            fullPageLines: 40,
            motions: [
                .documentEnd: .strokes([ConfigKeyStroke(.down, [.cmd])]),
                .documentStart: .disabled,
            ],
            actions: [.openLine: .disabled]
        )
    ),
    fixture("empty file", ""),
    fixture(
        "an unknown top-level key ignores only that entry — forward compatibility for M5 fields written ahead",
        """
        per_element:
          text_area: { strategy: ax }
        motions:
          line_end: [end]
        """,
        AppProfile(motions: [.lineEnd: .strokes([ConfigKeyStroke(.end)])]),
        warnings: [w("per_element", .unknownKey)]
    ),

    // name
    fixture("name is a display string", "name: Slack", AppProfile(name: "Slack")),
    fixture(
        "name as a map is ignored",
        "name: { first: Slack }",
        warnings: [w("name", .invalidValue("mapping"))]
    ),

    // strategy — accessibility/keyboard/auto. Anything else is warn + ignore for that entry, so sibling fields survive.
    fixture("unspecified strategy is the bundled default", "name: Slack", AppProfile(name: "Slack")),
    fixture("strategy: keyboard explicit", "strategy: keyboard", AppProfile(strategy: .keyboard)),
    fixture("strategy: auto explicit", "strategy: auto", AppProfile(strategy: .auto)),
    fixture(
        "strategy is lowercase only",
        "strategy: Accessibility",
        warnings: [w("strategy", .invalidValue("Accessibility"))]
    ),
    fixture(
        "a strategy outside the vocabulary ignores only that entry — siblings survive",
        """
        strategy: hybrid
        name: Slack
        """,
        AppProfile(name: "Slack"),
        warnings: [w("strategy", .invalidValue("hybrid"))]
    ),
    fixture(
        "strategy as a map is ignored",
        "strategy: { mode: accessibility }",
        warnings: [w("strategy", .invalidValue("mapping"))]
    ),

    // keyboard_family — same rules as strategy. Explicit-only, so unspecified = key_mapping.
    fixture("unspecified keyboard_family is key_mapping", "name: Slack", AppProfile(name: "Slack")),
    fixture(
        "keyboard_family: force_text explicit",
        "keyboard_family: force_text",
        AppProfile(keyboardFamily: .forceText)
    ),
    fixture(
        "explicit keyboard_family: key_mapping is the same as unspecified",
        "keyboard_family: key_mapping",
        AppProfile(keyboardFamily: .keyMapping)
    ),
    fixture(
        "a keyboard_family outside the vocabulary ignores only that entry — siblings survive",
        """
        keyboard_family: force-text
        name: Slack
        """,
        AppProfile(name: "Slack"),
        warnings: [w("keyboard_family", .invalidValue("force-text"))]
    ),
    fixture(
        "keyboard_family is lowercase only too",
        "keyboard_family: Force_Text",
        warnings: [w("keyboard_family", .invalidValue("Force_Text"))]
    ),

    // scroll — integers in 1...200 only. Scroll is an amplifying axis multiplied by the count, so it is capped.
    fixture(
        "scroll boundary values 1 and 200 are valid",
        "scroll: { half_page_lines: 1, full_page_lines: 200 }",
        AppProfile(halfPageLines: 1, fullPageLines: 200)
    ),
    fixture(
        "an out-of-range scroll ignores only that entry — siblings survive",
        """
        scroll:
          half_page_lines: 0
          full_page_lines: 40
        """,
        AppProfile(fullPageLines: 40),
        warnings: [w("scroll.half_page_lines", .invalidValue("0"))]
    ),
    fixture(
        "scroll above the cap or non-integer is ignored",
        """
        scroll:
          half_page_lines: 201
          full_page_lines: 20.5
        """,
        warnings: [
            w("scroll.half_page_lines", .invalidValue("201")),
            w("scroll.full_page_lines", .invalidValue("20.5")),
        ]
    ),
    fixture(
        "unknown key inside scroll",
        "scroll: { lines: 5 }",
        warnings: [w("scroll.lines", .unknownKey)]
    ),
    fixture(
        "scroll that is not a map is ignored wholesale",
        "scroll: [20, 40]",
        warnings: [w("scroll", .invalidValue("sequence"))]
    ),

    // motions
    fixture(
        "motion sequences preserve order",
        "motions: { document_start: [cmd-up, cmd-left] }",
        AppProfile(
            motions: [
                .documentStart: .strokes([ConfigKeyStroke(.up, [.cmd]), ConfigKeyStroke(.left, [.cmd])])
            ]
        )
    ),
    fixture(
        "an empty array is ignored, not disable — turning off requires an explicit disabled",
        "motions: { document_end: [] }",
        warnings: [w("motions.document_end", .invalidValue("[]"))]
    ),
    fixture(
        "if one token is broken, the whole motion entry is dropped",
        "motions: { document_end: [cmd-down, Cmd-Up] }",
        warnings: [w("motions.document_end[1]", .invalidKeyStroke("Cmd-Up"))]
    ),
    fixture(
        "disabled is lowercase only",
        "motions: { document_end: Disabled }",
        warnings: [w("motions.document_end", .invalidValue("Disabled"))]
    ),
    fixture(
        "a motion value that is neither a sequence nor disabled is ignored",
        "motions: { document_end: 3 }",
        warnings: [w("motions.document_end", .invalidValue("3"))]
    ),
    fixture(
        "unknown motion name",
        "motions: { teleport: [cmd-down] }",
        warnings: [w("motions.teleport", .unknownKey)]
    ),
    fixture(
        "append-only names are unknown motion names — override the base instead",
        "motions: { char_right_for_append: [right] }",
        warnings: [w("motions.char_right_for_append", .unknownKey)]
    ),

    // actions — v1 values are disabled only, with no sequence overrides.
    fixture(
        "the five action vocabulary entries",
        """
        actions:
          open_line: disabled
          paste: disabled
          undo: disabled
          redo: disabled
          scroll: disabled
        """,
        AppProfile(
            actions: [
                .openLine: .disabled, .paste: .disabled, .undo: .disabled, .redo: .disabled,
                .scroll: .disabled,
            ])
    ),
    fixture(
        "action sequence override — replaces the action's own key",
        "actions: { open_line: [shift-return] }",
        AppProfile(actions: [.openLine: .strokes([ConfigKeyStroke(.return, [.shift])])])
    ),
    fixture(
        "scroll, which has no key of its own, takes no sequence — overriding belongs to the line_down/line_up motions",
        "actions: { scroll: [page_down] }",
        warnings: [w("actions.scroll", .invalidValue("sequence"))]
    ),
    fixture(
        "disable is valid for scroll too",
        "actions: { scroll: disabled }",
        AppProfile(actions: [.scroll: .disabled])
    ),
    fixture(
        "an action value is either a sequence or disabled",
        "actions: { open_line: enabled }",
        warnings: [w("actions.open_line", .invalidValue("enabled"))]
    ),
    fixture(
        "if one token of an action sequence is broken, the whole entry is dropped — no half-right sequences",
        "actions: { open_line: [shift-return, nope] }",
        warnings: [w("actions.open_line[1]", .invalidKeyStroke("nope"))]
    ),
    fixture(
        "unknown action name",
        "actions: { teleport: disabled }",
        warnings: [w("actions.teleport", .unknownKey)]
    ),
]

@Test("profile parsing", arguments: appProfileFixtures)
func appProfileParsing(_ fixture: AppProfileFixture) {
    let outcome = AppProfileParser.parse(fixture.yaml, file: profileFile)

    #expect(outcome.value == fixture.profile)
    #expect(Set(outcome.warnings) == Set(fixture.warnings))
    #expect(outcome.error == nil)
}

@Test("a whole-file parse failure is treated as absent + returns an error")
func appProfileWholeFileFailure() {
    let outcome = AppProfileParser.parse("motions:\n  - x\n bad: :", file: profileFile)

    #expect(outcome.value == nil)
    #expect(outcome.error?.file == profileFile)
    #expect(outcome.warnings.isEmpty)
}

@Test("append-only motions inherit the base motion's override")
func appendMotionInheritsBaseOverride() {
    let strokes = ConfigOverride.strokes([ConfigKeyStroke(.end)])
    let profile = AppProfile(motions: [.lineEnd: strokes, .charRight: .disabled])

    #expect(profile.motionOverride(for: .lineEndForAppend) == strokes)
    #expect(profile.motionOverride(for: .charRightForAppend) == .disabled)
    #expect(profile.motionOverride(for: .wordForward) == nil)
}
