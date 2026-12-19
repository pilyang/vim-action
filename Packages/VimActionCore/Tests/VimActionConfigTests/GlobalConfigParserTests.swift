import Testing

@testable import VimActionConfig

/// The parse result of one config.yaml file. A nil `apps` expects a whole-file failure.
struct GlobalConfigFixture: Sendable, CustomTestStringConvertible {
    let name: String
    let yaml: String
    let apps: [String: Bool]?
    let warnings: [ConfigWarning]

    var testDescription: String { name }
}

private func fixture(
    _ name: String,
    _ yaml: String,
    apps: [String: Bool]? = [:],
    warnings: [ConfigWarning] = []
) -> GlobalConfigFixture {
    GlobalConfigFixture(name: name, yaml: yaml, apps: apps, warnings: warnings)
}

let globalConfigFixtures: [GlobalConfigFixture] = [
    fixture(
        "valid — on/off per bundle-id",
        """
        apps:
          com.mitchellh.ghostty: false
          com.exafunction.windsurf: true
        """,
        apps: ["com.mitchellh.ghostty": false, "com.exafunction.windsurf": true]
    ),
    fixture("empty file", ""),
    fixture("apps empty map", "apps: {}"),
    // Nothing after `apps:` is the everyday look of a file being edited, so it is quietly treated as absent.
    fixture("apps null section", "apps:"),
    fixture(
        "an unknown top-level key ignores only that entry — forward compatibility for M5 fields written ahead",
        """
        strategy: auto
        apps:
          com.a: true
        """,
        apps: ["com.a": true],
        warnings: [warning("strategy", .unknownKey)]
    ),
    fixture(
        "a non-bool value ignores only that entry — siblings survive",
        """
        apps:
          com.a: maybe
          com.b: true
        """,
        apps: ["com.b": true],
        warnings: [warning("apps.com.a", .invalidValue("maybe"))]
    ),
    fixture(
        "apps that is not a map is ignored wholesale",
        """
        apps:
          - com.a
          - com.b
        """,
        warnings: [warning("apps", .invalidValue("sequence"))]
    ),
    fixture(
        "a scalar root is ignored wholesale",
        "hello",
        warnings: [warning("", .invalidValue("hello"))]
    ),
    // YAML 1.1 scalar resolution is used as is — yes/no is a natural notation in a hand-edited file.
    fixture(
        "YAML boolean notations are accepted",
        """
        apps:
          com.a: yes
          com.b: no
        """,
        apps: ["com.a": true, "com.b": false]
    ),
]

@Test("config.yaml parsing", arguments: globalConfigFixtures)
func globalConfigParsing(_ fixture: GlobalConfigFixture) {
    let outcome = GlobalConfigParser.parse(fixture.yaml, file: testFile)

    #expect(outcome.value?.apps == fixture.apps)
    #expect(Set(outcome.warnings) == Set(fixture.warnings))
    #expect(outcome.error == nil)
}

/// A common mistake in hand editing, yet it **does not fold per entry** — Yams `compose` always throws on duplicate
/// mapping keys and has no tolerance option. The whole file becomes absent, so the app must surface this error.
@Test("a duplicate key within one mapping fails the whole file")
func duplicateKeysFailTheWholeFile() {
    let outcome = GlobalConfigParser.parse(
        """
        apps:
          com.a: false
          com.a: true
        """,
        file: testFile
    )

    #expect(outcome.value == nil)
    #expect(outcome.error != nil)
}

@Test("a whole-file parse failure is treated as absent + returns an error")
func globalConfigWholeFileFailure() {
    let outcome = GlobalConfigParser.parse("apps:\n  - x\n bad: :", file: testFile)

    #expect(outcome.value == nil)
    #expect(outcome.error?.file == testFile)
    #expect(outcome.warnings.isEmpty)
}
