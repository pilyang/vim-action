import VimEngine
import Yams

/// Reads a single `profiles/<bundle-id>.yaml` file.
enum AppProfileParser {
    /// The range of valid scroll values. Scroll is an amplifying axis multiplied as line count × count, so it is capped.
    /// The cap of 200 covers even a viewport on a portrait monitor with a small font, and the worst combination of 200 × 33 (the
    /// scroll count cap) = 6,600 strokes is still handled by chunked posting and the abort latch. Checking for positive values alone
    /// would still let a typo like `2000` run away.
    static let scrollLineRange = 1...200

    /// The mapping value meaning disable. Only lowercase is valid (no case tolerance).
    private static let disabledKeyword = "disabled"

    static func parse(_ yaml: String, file: String) -> ParseOutcome<AppProfile> {
        let collector = WarningCollector(file: file)

        let root: Node?
        switch composeRoot(yaml, file: file) {
        case .success(let node): root = node
        case .failure(let error): return .failed(error)
        }
        guard let root else { return .parsed(AppProfile(), []) }

        var name: String?
        var strategy = AppProfile.defaultStrategy
        var keyboardFamily: KeyboardFamily = .keyMapping
        var halfPageLines: Int?
        var fullPageLines: Int?
        var motions: [Motion: ConfigOverride] = [:]
        var actions: [ConfigAction: ConfigOverride] = [:]

        forEachEntry(of: root, at: "", collector) { key, value, path in
            switch key {
            case "name":
                name = stringValue(of: value, at: path, collector)
            case "strategy":
                // A value outside the vocabulary is **warn + ignore per entry** — sibling fields and the file survive.
                // The point is that a file written ahead of time with a value that does not exist yet (anything from the
                // `per_element` era) does not break wholesale the moment it ships.
                if let raw = stringValue(of: value, at: path, collector) {
                    if let parsed = ProfileStrategy(rawValue: raw) {
                        strategy = parsed
                    } else {
                        collector.warn(path, .invalidValue(raw))
                    }
                }
            case "keyboard_family":
                // Same rule as `strategy` — a value outside the vocabulary is warn + ignore for that entry.
                if let raw = stringValue(of: value, at: path, collector) {
                    if let parsed = KeyboardFamily(rawValue: raw) {
                        keyboardFamily = parsed
                    } else {
                        collector.warn(path, .invalidValue(raw))
                    }
                }
            case "scroll":
                forEachEntry(of: value, at: path, collector) { key, value, path in
                    switch key {
                    case "half_page_lines":
                        halfPageLines = intValue(
                            of: value, at: path, in: scrollLineRange, collector)
                    case "full_page_lines":
                        fullPageLines = intValue(
                            of: value, at: path, in: scrollLineRange, collector)
                    default:
                        return false
                    }
                    return true
                }
            case "motions":
                forEachEntry(of: value, at: path, collector) { name, value, path in
                    // Append-only names are not here — they inherit the base motion override, so they are unknown names.
                    guard let motion = MotionVocabulary.byName[name] else { return false }
                    if let override = override(of: value, at: path, collector) {
                        motions[motion] = override
                    }
                    return true
                }
            case "actions":
                forEachEntry(of: value, at: path, collector) { name, value, path in
                    guard let action = ConfigAction(rawValue: name) else { return false }
                    guard let override = override(of: value, at: path, collector) else {
                        return true
                    }
                    // A sequence for an action with no key of its own (`scroll`) has nothing to replace — fold it into the
                    // same warn + ignore as an unknown value. Disable is valid for every action.
                    if case .strokes = override, !action.hasOwnKey {
                        collector.warn(path, .invalidValue(describe(value)))
                        return true
                    }
                    actions[action] = override
                    return true
                }
            default:
                return false  // remaining M5 fields such as per_element fold into this (PR-E)
            }
            return true
        }

        let profile = AppProfile(
            name: name,
            strategy: strategy,
            keyboardFamily: keyboardFamily,
            halfPageLines: halfPageLines,
            fullPageLines: fullPageLines,
            motions: motions,
            actions: actions
        )
        return .parsed(profile, collector.warnings)
    }

    /// A `motions:` or `actions:` value — either a sequence or `disabled`. Why the scalar has to be split off first:
    /// Yams's `Node.string` is non-nil for any scalar, so "is it a string" cannot tell them apart.
    private static func override(
        of node: Node, at path: String, _ collector: WarningCollector
    ) -> ConfigOverride? {
        if case .scalar = node {
            return isDisabled(node, at: path, collector) ? .disabled : nil
        }
        return keyStrokes(of: node, at: path, collector).map(ConfigOverride.strokes)
    }

    /// Whether the value is the `disabled` keyword. Otherwise warns and returns false.
    private static func isDisabled(
        _ node: Node, at path: String, _ collector: WarningCollector
    ) -> Bool {
        guard case .scalar(let scalar) = node, scalar.string == disabledKeyword else {
            collector.warn(path, .invalidValue(describe(node)))
            return false
        }
        return true
    }
}
