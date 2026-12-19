/// Builds new `config.yaml` text with only one app's on/off changed.
///
/// **Never re-serializes (Yams dump)** — parse → modify → dump throws away the user's comments, key order and
/// formatting wholesale. Only line-based text edits are made instead: replace a value token / insert one line / append a block.
///
/// - Returns: The whole changed text. **`nil` is not a failure but "safely left untouched"**; the
///   caller falls back to opening the file so the user edits it by hand.
///
/// If this edit produced a duplicate key, Yams `compose` would throw and config.yaml would become **wholly invalid**,
/// at which point every app the user turned off would turn back on. So anything even slightly ambiguous returns `nil`,
/// and the result is returned **only after** actually parsing it **proves** it means what was intended.
public func settingAppEnabled(in yaml: String, bundleID: String, enabled: Bool) -> String? {
    // If characters that need quoting are mixed in, the line we write becomes a different key from the one we meant.
    guard isPlainKey(bundleID) else { return nil }
    // If the original is already invalid, leave it alone — it is not ours to fix; the user has to open it.
    guard let before = GlobalConfigParser.parse(yaml, file: "").value else { return nil }

    guard let edited = editingAppsEntry(yaml, bundleID: bundleID, enabled: enabled) else {
        return nil
    }

    // Self-verification: duplicate keys, a block inserted in the wrong place, broken indentation and damaged sibling entries are all caught here.
    var expected = before.apps
    expected[bundleID] = enabled
    guard let after = GlobalConfigParser.parse(edited, file: "").value, after.apps == expected
    else { return nil }
    return edited
}

/// Text edits only — the semantic check is the caller's (`settingAppEnabled`).
private func editingAppsEntry(_ yaml: String, bundleID: String, enabled: Bool) -> String? {
    let hadTrailingNewline = yaml.hasSuffix("\n")
    var lines = yaml.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if hadTrailingNewline { lines.removeLast() }
    let value = enabled ? "true" : "false"

    // The top-level `apps:` line. `keyLine` filters out comment lines, so `# com.a: false` does not match.
    let appsLines = lines.indices.filter { index in
        guard let key = keyLine(lines[index]) else { return false }
        return key.indent == 0 && key.name == "apps"
    }
    guard appsLines.count <= 1 else { return nil }  // already a duplicate key — the whole file is invalid
    guard let appsIndex = appsLines.first else {
        return joined(appendingAppsBlock(to: lines, entry: "\(bundleID): \(value)"), hadTrailingNewline)
    }
    // It has to be block style to slip a line in — flow style such as `apps: {}` is left alone.
    guard let appsKey = keyLine(lines[appsIndex]),
        valueParts(after: appsKey.colon, in: lines[appsIndex]).token.isEmpty
    else { return nil }

    // apps block = the following lines indented deeper. Blank lines and comment lines do not end the block.
    var entryIndent: Int?
    var lastEntry: Int?
    var matches: [(line: Int, colon: String.Index)] = []
    var index = appsIndex + 1
    while index < lines.count {
        let line = lines[index]
        let indent = leadingSpaces(of: line).count
        let rest = line.dropFirst(indent)
        if rest.isEmpty || rest.first == "#" {
            index += 1
            continue
        }
        guard indent > 0 else { break }  // next top-level key
        // Entry indentation is inherited from the block's first entry — deeper lines are not entries.
        if let key = keyLine(line), key.indent == (entryIndent ?? key.indent) {
            entryIndent = key.indent
            lastEntry = index
            if key.name == bundleID { matches.append((index, key.colon)) }
        }
        index += 1
    }

    // Duplicate keys are left alone — that file is already wholly invalid.
    guard matches.count <= 1 else { return nil }
    if let match = matches.first {
        lines[match.line] = replacingValue(in: lines[match.line], colon: match.colon, with: value)
    } else {
        // Insert after the last **entry** (not after comments following the block) — so we never step past
        // comments that belong to the next top-level key.
        let indent = String(repeating: " ", count: entryIndent ?? 2)
        lines.insert("\(indent)\(bundleID): \(value)", at: (lastEntry ?? appsIndex) + 1)
    }
    return joined(lines, hadTrailingNewline)
}

private func appendingAppsBlock(to lines: [String], entry: String) -> [String] {
    var out = lines
    if out.contains(where: { !isBlank($0) }) {
        // One blank line between the existing content and the new block.
        if let last = out.last, !isBlank(last) { out.append("") }
    } else {
        out = []  // empty file — replace the leftover blank lines with the block (so a new file does not start with a blank line)
    }
    out.append("apps:")
    out.append("  \(entry)")
    return out
}

private func joined(_ lines: [String], _ trailingNewline: Bool) -> String {
    lines.joined(separator: "\n") + (trailingNewline ? "\n" : "")
}

// MARK: - Line parsing (without Foundation — this target's invariant)

/// A `key: value` line. Blank lines, comment lines and lines without `:` are `nil`.
private struct KeyLine {
    let indent: Int
    let name: String
    /// Position of `:` — value token replacement touches only what follows it.
    let colon: String.Index
}

private func keyLine(_ line: String) -> KeyLine? {
    let indent = leadingSpaces(of: line).count
    let rest = line.dropFirst(indent)
    guard let first = rest.first, first != "#" else { return nil }
    guard let colon = rest.firstIndex(of: ":") else { return nil }
    return KeyLine(
        indent: indent,
        name: unquoted(trimmingTrailingSpaces(rest[rest.startIndex..<colon])),
        colon: colon)
}

/// Splits what follows `:` into (space before the value, value token, space after the value, trailing comment). Joining
/// the four restores the original text, so swapping only the value preserves indentation and comments.
private struct ValueParts {
    let leading: Substring
    let token: Substring
    let trailingSpaces: Substring
    let comment: Substring
}

private func valueParts(after colon: String.Index, in line: String) -> ValueParts {
    let after = line[line.index(after: colon)...]
    // A YAML comment starts only after whitespace — in `key:#x`, `#x` is a value, not a comment.
    var commentStart = after.endIndex
    var previous: Character = ":"
    var index = after.startIndex
    while index < after.endIndex {
        let character = after[index]
        if character == "#", previous == " " || previous == "\t" {
            commentStart = index
            break
        }
        previous = character
        index = after.index(after: index)
    }

    let head = after[after.startIndex..<commentStart]
    let leading = head.prefix(while: { $0 == " " || $0 == "\t" })
    let token = trimmingTrailingSpaces(head[leading.endIndex...])
    return ValueParts(
        leading: leading,
        token: token,
        trailingSpaces: head[token.endIndex...],
        comment: after[commentStart...])
}

private func replacingValue(in line: String, colon: String.Index, with value: String) -> String {
    let parts = valueParts(after: colon, in: line)
    let head = line[line.startIndex...colon]
    guard !parts.token.isEmpty else {
        // The line had an empty value (`com.a:`) — if there is a comment, one space is needed in between.
        return "\(head) \(value)\(parts.comment.isEmpty ? "" : " \(parts.comment)")"
    }
    return "\(head)\(parts.leading)\(value)\(parts.trailingSpaces)\(parts.comment)"
}

private func leadingSpaces(of line: String) -> Substring {
    line.prefix(while: { $0 == " " })
}

private func isBlank(_ line: String) -> Bool {
    line.allSatisfy { $0 == " " || $0 == "\t" }
}

private func trimmingTrailingSpaces(_ text: Substring) -> Substring {
    var end = text.endIndex
    while end > text.startIndex {
        let previous = text.index(before: end)
        guard text[previous] == " " || text[previous] == "\t" else { break }
        end = previous
    }
    return text[text.startIndex..<end]
}

private func unquoted(_ text: Substring) -> String {
    guard let first = text.first, first == "\"" || first == "'", text.count >= 2,
        text.last == first
    else { return String(text) }
    return String(text.dropFirst().dropLast())
}

/// Whether it can be written as a YAML key as is, unquoted. Every real bundle id passes; strings containing `:`, `#`,
/// whitespace or a leading indicator are stopped here.
private func isPlainKey(_ text: String) -> Bool {
    guard !text.isEmpty else { return false }
    return text.allSatisfy { character in
        character.isASCII
            && (character.isLetter || character.isNumber || character == "." || character == "-"
                || character == "_")
    }
}
