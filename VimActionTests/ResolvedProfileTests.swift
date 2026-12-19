//
//  ResolvedProfileTests.swift
//  VimActionTests
//

import Carbon.HIToolbox
import CoreGraphics
import Testing
import VimActionConfig
import VimEngine
@testable import VimAction

/// Golden for converting the config notation (`ConfigKeyStroke`) into execution keys (`KeyStroke`).
struct KeyStrokeConversionFixture: CustomTestStringConvertible {
    let config: ConfigKeyStroke
    let expected: KeyStroke

    init(_ key: ConfigKey, _ expected: KeyStroke, modifiers: Set<ConfigModifier> = []) {
        config = ConfigKeyStroke(key, modifiers)
        self.expected = expected
    }

    var testDescription: String { "\(config.key.rawValue)+\(config.modifiers.count)modifiers" }
}

/// All 11 keys — the conversion switch is exhaustive, so the compiler enforces adding a case,
/// and here we pin down that the values are right.
let keyStrokeConversionFixtures: [KeyStrokeConversionFixture] = [
    .init(.left, KeyStroke(kVK_LeftArrow)),
    .init(.right, KeyStroke(kVK_RightArrow)),
    .init(.up, KeyStroke(kVK_UpArrow)),
    .init(.down, KeyStroke(kVK_DownArrow)),
    .init(.return, KeyStroke(kVK_Return)),
    .init(.escape, KeyStroke(kVK_Escape)),
    .init(.tab, KeyStroke(kVK_Tab)),
    .init(.home, KeyStroke(kVK_Home)),
    .init(.end, KeyStroke(kVK_End)),
    .init(.pageUp, KeyStroke(kVK_PageUp)),
    .init(.pageDown, KeyStroke(kVK_PageDown)),
    // The 4 modifiers + combinations — the order-independent set becomes the union of flags.
    .init(.down, KeyStroke(kVK_DownArrow, [.maskCommand]), modifiers: [.cmd]),
    .init(.right, KeyStroke(kVK_RightArrow, [.maskAlternate]), modifiers: [.opt]),
    .init(.up, KeyStroke(kVK_UpArrow, [.maskControl]), modifiers: [.ctrl]),
    .init(.left, KeyStroke(kVK_LeftArrow, [.maskShift]), modifiers: [.shift]),
    .init(.end, KeyStroke(kVK_End, [.maskCommand, .maskShift]), modifiers: [.cmd, .shift]),
]

struct ResolvedProfileTests {
    @Test("Config key tokens convert to execution keycodes and flags", arguments: keyStrokeConversionFixtures)
    func convertsConfigKeyStroke(_ fixture: KeyStrokeConversionFixture) {
        #expect(KeyStroke(fixture.config) == fixture.expected)
    }

    @Test("Sequence overrides are converted to KeyStroke at load time and stored")
    func bakesStrokeOverrides() {
        let profile = ResolvedProfile(
            AppProfile(motions: [.documentEnd: .strokes([ConfigKeyStroke(.end, [.cmd])])]))
        #expect(profile.motionOverrides[.documentEnd] == .strokes([KeyStroke(kVK_End, [.maskCommand])]))
        #expect(profile.motionOverrides[.documentStart] == nil, "A motion without an override has no entry")
    }

    @Test("A disabled override is stored as is")
    func bakesDisabledOverrides() {
        let profile = ResolvedProfile(AppProfile(motions: [.documentStart: .disabled]))
        #expect(profile.motionOverrides[.documentStart] == .disabled)
    }

    /// Append-only motions (a/A) are not in the config vocabulary — they must inherit the override or disable of the base motion
    /// (`char_right`/`line_end`) at baking time so that the adapter lookup does not need to know about inheritance again.
    @Test("Append-only motions inherit the base motion's override")
    func appendMotionsInheritBaseOverrides() {
        let profile = ResolvedProfile(
            AppProfile(motions: [
                .charRight: .strokes([ConfigKeyStroke(.right, [.cmd])]),
                .lineEnd: .disabled,
            ]))
        #expect(
            profile.motionOverrides[.charRightForAppend]
                == .strokes([KeyStroke(kVK_RightArrow, [.maskCommand])]))
        #expect(profile.motionOverrides[.lineEndForAppend] == .disabled)
    }

    @Test("scroll, name and action disables pass through as is")
    func carriesScalarFields() {
        let profile = ResolvedProfile(
            AppProfile(
                name: "Slack", strategy: .accessibility, halfPageLines: 12, fullPageLines: 24,
                actions: [.openLine: .disabled]))
        #expect(profile.name == "Slack")
        #expect(profile.strategy == .accessibility)
        #expect(profile.halfPageLines == 12)
        #expect(profile.fullPageLines == 24)
        #expect(profile.actionOverrides == [.openLine: .disabled])
    }

    /// The strategy is carried **as declared** — folding is the callback's job, and the original must remain here
    /// so that an execution derived from auto can be told apart from an explicit `accessibility`.
    @Test("All three strategy words pass through as is")
    func carriesEveryStrategy() {
        for strategy in ProfileStrategy.allCases {
            #expect(ResolvedProfile(AppProfile(strategy: strategy)).strategy == strategy)
        }
    }

    @Test("keyboard_family passes through as is")
    func carriesKeyboardFamily() {
        #expect(ResolvedProfile(AppProfile()).keyboardFamily == .keyMapping)
        #expect(
            ResolvedProfile(AppProfile(keyboardFamily: .forceText)).keyboardFamily == .forceText)
    }

    /// The window the mapper looks through is a named property — `ConfigAction` does not leak into the execution layer
    /// here. Folding a disable to `nil` is also part of the contract (the adapter filters it out earlier).
    @Test("An action's own key override is exposed as a named property")
    func exposesActionKeyOverrides() {
        let profile = ResolvedProfile(
            AppProfile(actions: [
                .openLine: .strokes([ConfigKeyStroke(.return, [.shift])]),
                .undo: .disabled,
            ]))

        #expect(profile.newLineStrokes == [KeyStroke(kVK_Return, [.maskShift])])
        #expect(profile.undoStrokes == nil, "A disable never reaches the mapper")
        #expect(profile.pasteStrokes == nil)
        #expect(profile.redoStrokes == nil)
    }

    @Test(".empty has no overrides — every mapper uses its built-in table as is")
    func emptyHasNoOverrides() {
        #expect(ResolvedProfile.empty.motionOverrides.isEmpty)
        #expect(ResolvedProfile.empty.actionOverrides.isEmpty)
        #expect(ResolvedProfile.empty.newLineStrokes == nil)
        #expect(ResolvedProfile.empty.halfPageLines == nil)
        #expect(ResolvedProfile.empty.fullPageLines == nil)
        // `.empty` is the builtIn re-lookup sentinel, so it **does not follow** the bundled default strategy — if this
        // moved with `defaultStrategy`, "no override" would come to mean the strategy too.
        #expect(ResolvedProfile.empty.strategy == .keyboard)
    }

    /// The value for an app with no profile file. It must consume **the same constant** as the parser default so that
    /// "no file" and "file present but field missing" do not behave differently.
    @Test(".noProfile carries the bundled default strategy")
    func noProfileCarriesBundledDefault() {
        #expect(ResolvedProfile.noProfile.strategy == AppProfile.defaultStrategy)
        #expect(ResolvedProfile.noProfile.keyboardFamily == .keyMapping)
        #expect(ResolvedProfile.noProfile.motionOverrides.isEmpty)
        #expect(ResolvedProfile.noProfile.actionOverrides.isEmpty)
    }
}
