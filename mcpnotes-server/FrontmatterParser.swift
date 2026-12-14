import Foundation

/// Parses and serializes the YAML frontmatter block at the top of every note file.
///
/// Duplicated from the main app target (same logic, no shared framework) — `mcpnotes-server`
/// does not depend on `mcpnotes-app`, so keep this in sync with the app's `FrontmatterParser`
/// when the file format changes.
///
/// Format:
/// ```
/// ---
/// uid: <UUID>
/// tags: [tag1, tag2]
/// bookmarked: true        ← optional; omitted when false
/// ---
///
/// Markdown body…
/// ```
/// Only the `uid`, `tags` (inline array) and `bookmarked` keys are understood; other lines are ignored.
struct FrontmatterParser {
    /// The fields extracted from a note file.
    struct ParseResult {
        /// The note's stable identifier.
        let uid: UUID
        /// Tags from the inline `tags: [...]` array (empty if absent or malformed).
        let tags: [String]
        /// `true` only if the frontmatter contains `bookmarked: true`.
        let bookmarked: Bool
        /// Everything after the closing `---`, minus the single blank separator line.
        let body: String
    }

    /// Parses a note file's full contents.
    ///
    /// - Parameter content: The complete `.md` file text.
    /// - Returns: The parsed fields, or `nil` if the file does not start with `---`, has no closing
    ///   `---`, or lacks a valid `uid`. Such files are skipped by ``NotesService/loadAll()``.
    static func parse(_ content: String) -> ParseResult? {
        let lines = content.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return nil }

        var closingIndex: Int?
        for i in 1..<lines.count {
            if lines[i].trimmingCharacters(in: .whitespaces) == "---" {
                closingIndex = i
                break
            }
        }
        guard let end = closingIndex else { return nil }

        let frontmatterLines = Array(lines[1..<end])
        // `serialize` always inserts exactly one blank line between the closing
        // `---` and the body. Strip only that single separator line here so parse
        // is a true inverse of serialize — trimming *all* leading/trailing
        // newlines would silently drop blank lines intentionally present in the body.
        var bodyLines = Array(lines[(end + 1)...])
        if bodyLines.first == "" {
            bodyLines.removeFirst()
        }
        let body = bodyLines.joined(separator: "\n")

        var uid: UUID?
        var tags: [String] = []
        var bookmarked = false

        for line in frontmatterLines {
            if line.hasPrefix("uid:") {
                let value = line.dropFirst("uid:".count).trimmingCharacters(in: .whitespaces)
                uid = UUID(uuidString: String(value))
            } else if line.hasPrefix("tags:") {
                let value = line.dropFirst("tags:".count).trimmingCharacters(in: .whitespaces)
                tags = parseInlineArray(String(value))
            } else if line.hasPrefix("bookmarked:") {
                let value = line.dropFirst("bookmarked:".count).trimmingCharacters(in: .whitespaces)
                bookmarked = value == "true"
            }
        }

        guard let uid else { return nil }
        return ParseResult(uid: uid, tags: tags, bookmarked: bookmarked, body: body)
    }

    /// Builds a complete note file from its fields; the inverse of ``parse(_:)``.
    ///
    /// - Parameters:
    ///   - uid: The note's identifier.
    ///   - tags: Tags written as an inline array (`[]` when empty).
    ///   - isBookmarked: Adds `bookmarked: true` when set; omitted otherwise.
    ///   - body: The markdown body, written after one blank line.
    /// - Returns: The file contents.
    static func serialize(uid: UUID, tags: [String], isBookmarked: Bool = false, body: String) -> String {
        let tagList = tags.isEmpty ? "[]" : "[" + tags.joined(separator: ", ") + "]"
        let bookmarkedLine = isBookmarked ? "\nbookmarked: true" : ""
        return """
        ---
        uid: \(uid.uuidString)
        tags: \(tagList)\(bookmarkedLine)
        ---

        \(body)
        """
    }

    /// Parses `[a, b, c]` into trimmed, non-empty elements; returns `[]` if not bracketed.
    private static func parseInlineArray(_ value: String) -> [String] {
        var s = value.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("["), s.hasSuffix("]") else { return [] }
        s = String(s.dropFirst().dropLast())
        guard !s.isEmpty else { return [] }
        return s.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
