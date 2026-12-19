import Testing

@testable import VimActionConfig

/// The parse result of one `[modifier-]key` token. nil means a token that must be rejected.
struct TokenFixture: Sendable, CustomTestStringConvertible {
    let token: String
    let expected: ConfigKeyStroke?

    var testDescription: String { "\"\(token)\"" }
}

private func ok(_ token: String, _ key: ConfigKey, _ modifiers: Set<ConfigModifier> = [])
    -> TokenFixture
{
    TokenFixture(token: token, expected: ConfigKeyStroke(key, modifiers))
}

private func rejected(_ token: String) -> TokenFixture {
    TokenFixture(token: token, expected: nil)
}

let validTokenFixtures: [TokenFixture] = [
    ok("down", .down),
    ok("page_up", .pageUp),
    ok("cmd-down", .down, [.cmd]),
    ok("shift-cmd-down", .down, [.shift, .cmd]),
    ok("opt-ctrl-tab", .tab, [.opt, .ctrl]),
    ok("cmd-opt-ctrl-shift-return", .return, [.cmd, .opt, .ctrl, .shift]),
    // Duplicate modifiers are absorbed by the set — not a typo, but the meaning does not diverge.
    ok("cmd-cmd-down", .down, [.cmd]),
]

/// No case tolerance is the contract — `Cmd-Down` is treated the same as an unknown keyword.
let nonLowercaseTokenFixtures: [TokenFixture] = [
    rejected("Cmd-Down"),
    rejected("DOWN"),
    rejected("Page_Up"),
    rejected("cmd-Down"),
]

let malformedTokenFixtures: [TokenFixture] = [
    rejected(""),
    rejected("cmd-"),
    rejected("-down"),
    rejected("cmd--down"),
    rejected("cmd_down"),  // the separator is `-`
    rejected("page-up"),  // the separator inside a key name is `_`
    rejected("down-cmd"),  // the key always comes last
    rejected("cmd"),  // modifier only
]

let unknownVocabularyTokenFixtures: [TokenFixture] = [
    rejected("hyper-down"),
    rejected("super-tab"),
    rejected("a"),
    rejected("cmd-z"),  // character keys depend on the layout, so v1 excludes them
    rejected("f1"),
]

@Test("valid tokens", arguments: validTokenFixtures)
func validTokens(_ fixture: TokenFixture) {
    #expect(ConfigKeyStroke(token: fixture.token) == fixture.expected)
}

@Test("non-lowercase tokens are rejected", arguments: nonLowercaseTokenFixtures)
func nonLowercaseTokens(_ fixture: TokenFixture) {
    #expect(ConfigKeyStroke(token: fixture.token) == nil)
}

@Test("malformed tokens are rejected", arguments: malformedTokenFixtures)
func malformedTokens(_ fixture: TokenFixture) {
    #expect(ConfigKeyStroke(token: fixture.token) == nil)
}

@Test("unknown vocabulary tokens are rejected", arguments: unknownVocabularyTokenFixtures)
func unknownVocabularyTokens(_ fixture: TokenFixture) {
    #expect(ConfigKeyStroke(token: fixture.token) == nil)
}

/// All eleven key names parse to their own raw value — adding a key and forgetting its name breaks here.
@Test("all v1 key names", arguments: ConfigKey.allCases)
func everyKeyNameParses(_ key: ConfigKey) {
    #expect(ConfigKeyStroke(token: key.rawValue) == ConfigKeyStroke(key))
}

@Test("modifier order does not matter")
func modifierOrderIsIrrelevant() {
    #expect(ConfigKeyStroke(token: "cmd-shift-down") == ConfigKeyStroke(token: "shift-cmd-down"))
}

@Test("the v1 vocabulary is 11 keys and 4 modifiers")
func vocabularySize() {
    #expect(ConfigKey.allCases.count == 11)
    #expect(ConfigModifier.allCases.count == 4)
}
