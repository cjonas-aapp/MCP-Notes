import Foundation

/// Pure string algorithms for list editing behaviour: continuation prefix and renumbering.
///
/// Platform-independent (Foundation only) so both `MarkdownTextView` implementations — the
/// `NSTextView` one on macOS and the `UITextView` one on iOS — share the same behaviour: on
/// Enter they call ``info(for:)`` to continue a list, and after edits they apply
/// ``renumberingReplacements(in:)`` to keep numbered lists sequential. Stateless static API.
public struct MarkdownListContinuation {
    /// Returns `(prefixLength, continuationPrefix)` for a list line, or `nil` if not a list item.
    ///
    /// Recognizes bullets (`- `, `* `, `+ `), task items (`- [ ] `, `- [x] `, `- [X] ` — always
    /// continued as an unchecked `- [ ] `), and numbered items (`N. ` → `N+1. `), each with
    /// leading spaces/tabs preserved in the continuation. A line wrapped entirely in
    /// strikethrough (`~~- item~~`) is parsed after its `~~`; the continuation is not struck.
    ///
    /// - Parameter line: A single line of text (without its trailing newline).
    /// - Returns: `prefixLength` — characters of the existing marker including indentation (used
    ///   by callers to detect an empty item, which ends the list instead of continuing it);
    ///   `continuation` — the prefix to insert on the new line. `nil` if `line` isn't a list item.
    public static func info(for line: String) -> (prefixLength: Int, continuation: String)? {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        let indent = String(line.prefix(line.count - trimmed.count))

        // Whole line struck through including the marker: `~~- item~~`.
        // Parse the marker after the opening `~~`; the continuation is not struck through.
        if trimmed.hasPrefix("~~") {
            let inner = String(trimmed.dropFirst(2))
            guard let (len, cont) = info(for: inner) else { return nil }
            return (indent.count + 2 + len, cont.hasPrefix(indent) ? cont : indent + cont)
        }

        for marker in ["- [ ] ", "- [x] ", "- [X] "] {
            if trimmed.hasPrefix(marker) { return (indent.count + marker.count, indent + "- [ ] ") }
        }
        for marker in ["- ", "* ", "+ "] {
            if trimmed.hasPrefix(marker) { return (indent.count + marker.count, indent + marker) }
        }
        var digits = ""
        var rest = String(trimmed)
        while let ch = rest.first, ch.isNumber { digits.append(ch); rest = String(rest.dropFirst()) }
        if !digits.isEmpty, rest.hasPrefix(". "), let n = Int(digits) {
            return (indent.count + digits.count + 2, indent + "\(n + 1). ")
        }
        return nil
    }

    /// Returns `(range, replacement)` pairs for numbered list items that are out of sequence.
    /// Apply in reverse order to preserve range validity.
    ///
    /// Each indentation level keeps its own counter, seeded by the first item's number (so a
    /// list may start at any number); blank lines don't break a list, but any other non-list
    /// line resets all counters. Only the `indent + digits + ". "` prefix is replaced.
    ///
    /// - Parameter string: The whole document text.
    /// - Returns: `NSRange`s (UTF-16, for `NSTextStorage`/`UITextView`) in ascending order, each
    ///   paired with its corrected prefix.
    public static func renumberingReplacements(in string: String) -> [(NSRange, String)] {
        let nsStr = string as NSString
        let length = nsStr.length
        var pos = 0
        var replacements: [(NSRange, String)] = []
        var contexts: [String: Int] = [:]

        while pos < length {
            let lineRange = nsStr.lineRange(for: NSRange(location: pos, length: 0))
            let line = nsStr.substring(with: lineRange)
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            let indent = String(line.prefix(line.count - trimmed.count))
            var digits = ""
            var rest = String(trimmed)
            while let ch = rest.first, ch.isNumber { digits.append(ch); rest = String(rest.dropFirst()) }

            if !digits.isEmpty, rest.hasPrefix(". "), let n = Int(digits) {
                if let expected = contexts[indent] {
                    if n != expected {
                        let oldLen = indent.count + digits.count + 2
                        replacements.append((NSRange(location: lineRange.location, length: oldLen), indent + "\(expected). "))
                    }
                    contexts[indent] = expected + 1
                } else {
                    contexts[indent] = n + 1
                }
            } else if !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                contexts.removeAll()
            }
            pos = NSMaxRange(lineRange)
        }

        return replacements
    }
}
