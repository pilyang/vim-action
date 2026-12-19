import Yams

/// The parse result of one file. `value == nil` means a whole-file parse failure — that file is treated as absent.
struct ParseOutcome<Value> {
    let value: Value?
    let warnings: [ConfigWarning]
    let error: ConfigError?

    static func parsed(_ value: Value, _ warnings: [ConfigWarning]) -> ParseOutcome {
        ParseOutcome(value: value, warnings: warnings, error: nil)
    }

    static func failed(_ error: ConfigError) -> ParseOutcome {
        ParseOutcome(value: nil, warnings: [], error: error)
    }
}

/// A collector for warnings during parsing.
///
/// **Being a reference type is intentional** — with a value type + `inout`, the collector passed to `forEachEntry` would be
/// touched again inside that closure, causing an exclusive access violation.
final class WarningCollector {
    let file: String
    private(set) var warnings: [ConfigWarning] = []

    init(file: String) {
        self.file = file
    }

    func warn(_ path: String, _ kind: ConfigWarning.Kind) {
        warnings.append(ConfigWarning(file: file, path: path, kind: kind))
    }
}

/// YAML text to the root node. An empty document is a `nil` node; a whole-file failure is `ConfigError`.
func composeRoot(_ yaml: String, file: String) -> Result<Node?, ConfigError> {
    do {
        return .success(try Yams.compose(yaml: yaml))
    } catch {
        return .failure(ConfigError(file: file, message: "\(error)"))
    }
}

/// The original text of a value, carried in warning messages. A scalar gives its text; anything else, its kind name.
func describe(_ node: Node) -> String {
    switch node {
    case .scalar(let scalar): scalar.string
    case .sequence: "sequence"
    case .mapping: "mapping"
    default: "unsupported"  // anchors, aliases, etc. — node kinds the v1 schema does not use
    }
}

/// Whether the key has an empty value (nothing after `apps:`). That is the everyday look of a file being edited,
/// so it is treated as "absent", not as an error.
private func isNull(_ node: Node) -> Bool {
    if case .scalar(let scalar) = node { return scalar.string.isEmpty || node.null != nil }
    return false
}

/// Iterates over a mapping node. Every loop in both parsers goes through this one.
///
/// - If null, no entry is visited (no warning).
/// - If not a mapping, it folds into a single `invalidValue` warning.
/// - A key for which `handle` returns `false` becomes an `unknownKey` warning — an unknown key in a fixed field and
///   an unknown motion or action name are handled the same way, and `path` tells them apart.
/// - The third argument of `handle` is the joined child path. Parsers do no string assembly.
func forEachEntry(
    of node: Node,
    at path: String,
    _ warnings: WarningCollector,
    _ handle: (_ key: String, _ value: Node, _ childPath: String) -> Bool
) {
    guard !isNull(node) else { return }
    guard let mapping = node.mapping else {
        warnings.warn(path, .invalidValue(describe(node)))
        return
    }

    for (keyNode, value) in mapping {
        guard case .scalar(let keyScalar) = keyNode else {
            warnings.warn(path, .invalidValue(describe(keyNode)))
            continue
        }
        let key = keyScalar.string
        let childPath = path.isEmpty ? key : "\(path).\(key)"
        if !handle(key, value, childPath) {
            warnings.warn(childPath, .unknownKey)
        }
    }
}

/// A string scalar. Warns and returns nil if not a scalar.
func stringValue(of node: Node, at path: String, _ warnings: WarningCollector) -> String? {
    guard case .scalar(let scalar) = node else {
        warnings.warn(path, .invalidValue(describe(node)))
        return nil
    }
    return scalar.string
}

/// A boolean. Uses YAML 1.1 resolution as is (`yes`/`no` are valid too).
func boolValue(of node: Node, at path: String, _ warnings: WarningCollector) -> Bool? {
    guard let value = node.bool else {
        warnings.warn(path, .invalidValue(describe(node)))
        return nil
    }
    return value
}

/// An integer within range. Read directly from the original text, not `node.int`, so values like `20.5` or `true` do not slip through.
func intValue(
    of node: Node, at path: String, in range: ClosedRange<Int>, _ warnings: WarningCollector
) -> Int? {
    guard case .scalar(let scalar) = node, let value = Int(scalar.string), range.contains(value)
    else {
        warnings.warn(path, .invalidValue(describe(node)))
        return nil
    }
    return value
}

/// A key stroke sequence. An empty array, a non-scalar element or a token failure all warn and **drop the whole entry** (nil) —
/// building a half-right sequence would shake the mapper invariant "supported ⟹ non-empty sequence".
func keyStrokes(of node: Node, at path: String, _ warnings: WarningCollector) -> [ConfigKeyStroke]?
{
    guard let sequence = node.sequence else {
        warnings.warn(path, .invalidValue(describe(node)))
        return nil
    }
    guard !sequence.isEmpty else {
        // An empty array is not disable — the intent to turn something off must be stated explicitly with `disabled`.
        warnings.warn(path, .invalidValue("[]"))
        return nil
    }

    var strokes: [ConfigKeyStroke] = []
    for (index, element) in sequence.enumerated() {
        let elementPath = "\(path)[\(index)]"
        guard case .scalar(let scalar) = element else {
            warnings.warn(elementPath, .invalidValue(describe(element)))
            return nil
        }
        guard let stroke = ConfigKeyStroke(token: scalar.string) else {
            warnings.warn(elementPath, .invalidKeyStroke(scalar.string))
            return nil
        }
        strokes.append(stroke)
    }
    return strokes
}
