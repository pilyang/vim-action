import Testing

@testable import VimActionConfig

/// The real bundled `VimAction/BundledConfig/config.yaml` — it has header comments, section comments and trailing
/// comments, so it checks in a real-world shape that editing never touches the formatting of the user's file.
private let bundledConfig = """
    # VimAction — per-app on/off (bundle id -> bool map).
    # Apps not listed here are on by default. To find an app's bundle id:
    #   osascript -e 'id of app "Slack"'
    apps:
      # Terminals with their own Vim keybindings — double interpretation breaks both.
      com.mitchellh.ghostty: false
      # Editors that usually have a Vim extension.
      com.microsoft.VSCode: false
      com.todesktop.230313mzl4w4u92: false # Cursor

    """

/// The path that swaps only the value token — not a single other byte may change.
struct AppEnableValueReplacementTests {
    @Test("an existing entry changes only its value token")
    func replacesValueToken() {
        let yaml = """
            apps:
              com.a: true
              com.b: false

            """

        #expect(
            settingAppEnabled(in: yaml, bundleID: "com.a", enabled: false) == """
                apps:
                  com.a: false
                  com.b: false

                """)
    }

    @Test("trailing comments, indentation and other comments in the file are all preserved")
    func preservesCommentsAndIndentation() {
        let edited = settingAppEnabled(
            in: bundledConfig, bundleID: "com.todesktop.230313mzl4w4u92", enabled: true)

        #expect(
            edited
                == bundledConfig.replacingLine(
                    "  com.todesktop.230313mzl4w4u92: false # Cursor",
                    with: "  com.todesktop.230313mzl4w4u92: true # Cursor"))
    }

    @Test("whitespace around the value is also left as in the original")
    func preservesSpacingAroundValue() {
        #expect(
            settingAppEnabled(in: "apps:\n  com.a:   false   # note\n", bundleID: "com.a", enabled: true)
                == "apps:\n  com.a:   true   # note\n")
    }

    @Test("a line with an empty value gets the value filled in")
    func fillsInMissingValue() {
        #expect(
            settingAppEnabled(in: "apps:\n  com.a:\n", bundleID: "com.a", enabled: false)
                == "apps:\n  com.a: false\n")
        #expect(
            settingAppEnabled(in: "apps:\n  com.a: # note\n", bundleID: "com.a", enabled: false)
                == "apps:\n  com.a: false # note\n")
    }

    @Test("if the value is already the same, the text does not change by a single character")
    func isIdempotent() {
        #expect(settingAppEnabled(in: bundledConfig, bundleID: "com.microsoft.VSCode", enabled: false) == bundledConfig)
    }
}

/// The insertion path for when the entry is missing.
struct AppEnableInsertionTests {
    @Test("inserts after the block's last entry and inherits its indentation")
    func insertsAfterLastEntry() {
        let yaml = """
            apps:
                com.a: false
                com.b: true
            """

        #expect(
            settingAppEnabled(in: yaml, bundleID: "com.new", enabled: false) == """
                apps:
                    com.a: false
                    com.b: true
                    com.new: false
                """)
    }

    @Test("if the block is empty, the entry becomes the first with 2-space indentation")
    func insertsIntoEmptyBlock() {
        #expect(
            settingAppEnabled(in: "apps:\n", bundleID: "com.a", enabled: false)
                == "apps:\n  com.a: false\n")
    }

    @Test("blank lines and comment lines do not end the block — insertion goes after the last entry")
    func blankAndCommentLinesDoNotEndTheBlock() {
        let yaml = """
            apps:
              com.a: false

              # next app later
              com.b: true
            # end-of-file comment
            """

        #expect(
            settingAppEnabled(in: yaml, bundleID: "com.new", enabled: false) == """
                apps:
                  com.a: false

                  # next app later
                  com.b: true
                  com.new: false
                # end-of-file comment
                """)
    }

    @Test("an entry-like line inside a comment does not match")
    func commentedOutEntryIsNotAMatch() {
        let yaml = """
            apps:
              # com.a: false
              com.b: true

            """

        #expect(
            settingAppEnabled(in: yaml, bundleID: "com.a", enabled: false) == """
                apps:
                  # com.a: false
                  com.b: true
                  com.a: false

                """)
    }

    @Test("inserts inside the block even when another top-level key follows apps")
    func insertsBeforeNextTopLevelKey() {
        let yaml = """
            apps:
              com.a: false
            other:
              x: 1

            """

        #expect(
            settingAppEnabled(in: yaml, bundleID: "com.new", enabled: true) == """
                apps:
                  com.a: false
                  com.new: true
                other:
                  x: 1

                """)
    }
}

/// When the `apps:` key itself is missing — a block is appended at the end of the file.
struct AppEnableBlockAppendTests {
    @Test("if there is no apps key, a block is appended at the end of the file — existing content unchanged")
    func appendsBlockWhenAppsIsMissing() {
        let yaml = """
            # my settings
            other: 1

            """

        #expect(
            settingAppEnabled(in: yaml, bundleID: "com.a", enabled: false) == """
                # my settings
                other: 1

                apps:
                  com.a: false

                """)
    }

    @Test("an empty file is left with only the block")
    func appendsBlockToEmptyFile() {
        #expect(settingAppEnabled(in: "", bundleID: "com.a", enabled: false) == "apps:\n  com.a: false")
        #expect(settingAppEnabled(in: "\n", bundleID: "com.a", enabled: false) == "apps:\n  com.a: false\n")
    }

    @Test("a block is appended even after a comment-only file")
    func appendsAfterCommentOnlyFile() {
        #expect(
            settingAppEnabled(in: "# nothing here yet\n", bundleID: "com.a", enabled: true)
                == "# nothing here yet\n\napps:\n  com.a: true\n")
    }
}

/// `nil` = "safely left untouched". The caller falls back to opening the file.
struct AppEnableRefusalTests {
    @Test("a file with duplicate keys is left untouched")
    func refusesDuplicateKeys() {
        #expect(
            settingAppEnabled(in: "apps:\n  com.a: false\n  com.a: true\n", bundleID: "com.b", enabled: false)
                == nil)
        #expect(
            settingAppEnabled(in: "apps:\n  com.a: false\napps:\n  com.b: true\n", bundleID: "com.a", enabled: true)
                == nil)
    }

    @Test("a bundle id that needs quoting is left untouched", arguments: [
        "com.a b", "has:colon", "#hash", "", "- dash", "id#note", "\"quoted\"",
    ])
    func refusesBundleIDsNeedingQuotes(_ bundleID: String) {
        #expect(settingAppEnabled(in: "apps:\n  com.a: false\n", bundleID: bundleID, enabled: false) == nil)
    }

    @Test("flow-style apps is left untouched — a line cannot be slipped in")
    func refusesFlowMapping() {
        #expect(settingAppEnabled(in: "apps: {}\n", bundleID: "com.a", enabled: false) == nil)
        #expect(
            settingAppEnabled(in: "apps: {com.a: false}\n", bundleID: "com.a", enabled: true) == nil)
    }

    @Test("an already invalid file is left untouched — it is not ours to fix; the user has to open it")
    func refusesAlreadyBrokenFile() {
        #expect(settingAppEnabled(in: "apps: [broken\n", bundleID: "com.a", enabled: false) == nil)
    }
}

/// Reads the edit result back with the real parser and asserts its meaning — the same contract as the pure function's
/// self-verification, but here it checks that **the intended value comes out** (self-verification checks "nil if not as intended").
struct AppEnableRoundTripTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let name: String
        let yaml: String
        let bundleID: String
        let enabled: Bool

        var testDescription: String { name }
    }

    static let cases: [Case] = [
        Case(name: "replace existing entry", yaml: "apps:\n  com.a: true\n", bundleID: "com.a", enabled: false),
        Case(name: "insert new entry next to a sibling", yaml: "apps:\n  com.a: true\n", bundleID: "com.b", enabled: false),
        Case(name: "empty block", yaml: "apps:\n", bundleID: "com.a", enabled: false),
        Case(name: "apps key missing", yaml: "other: 1\n", bundleID: "com.a", enabled: false),
        Case(name: "empty file", yaml: "", bundleID: "com.a", enabled: true),
        Case(name: "bundled config replace", yaml: bundledConfig, bundleID: "com.microsoft.VSCode", enabled: true),
        Case(name: "bundled config insert", yaml: bundledConfig, bundleID: "com.tinyspeck.slackmacgap", enabled: false),
    ]

    @Test("the edit result reads as intended through GlobalConfigParser", arguments: cases)
    func roundTripsThroughTheParser(_ testCase: Case) throws {
        let edited = try #require(
            settingAppEnabled(in: testCase.yaml, bundleID: testCase.bundleID, enabled: testCase.enabled))
        let before = GlobalConfigParser.parse(testCase.yaml, file: testFile)
        let after = GlobalConfigParser.parse(edited, file: testFile)

        #expect(after.error == nil)
        // Not a single sibling entry changes; only the target gets the intended value.
        var expected = before.value?.apps ?? [:]
        expected[testCase.bundleID] = testCase.enabled
        #expect(after.value?.apps == expected)
    }

    @Test("presence or absence of a trailing newline is preserved — for replace, insert and block append alike")
    func preservesTrailingNewline() {
        for (yaml, bundleID) in [
            ("apps:\n  com.a: true", "com.a"),  // value replacement
            ("apps:\n  com.a: true", "com.b"),  // insert after the last entry
            ("other: 1", "com.a"),  // block append at end of file
        ] {
            #expect(
                settingAppEnabled(in: yaml, bundleID: bundleID, enabled: false)?.hasSuffix("\n")
                    == false, "no trailing newline in the original means none in the result")
            #expect(
                settingAppEnabled(in: yaml + "\n", bundleID: bundleID, enabled: false)?
                    .hasSuffix("\n") == true, "if there is one, it stays")
        }
    }
}

extension String {
    /// For fixture assertions — expresses that exactly one line changed.
    fileprivate func replacingLine(_ line: String, with replacement: String) -> String {
        split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0) == line ? replacement : String($0) }
            .joined(separator: "\n")
    }
}
