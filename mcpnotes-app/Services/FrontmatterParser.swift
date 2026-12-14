import Foundation

/// Parses and serializes the YAML frontmatter block in note files.
///
/// Expected format:
/// ```
/// ---
/// uid: <UUID>
/// tags: [tag1, tag2]
/// bookmarked: true   (optional; omitted when false)
/// ---
///
/// Markdown body…
/// ```
///
/// Service layer, pure string logic with a static API (stateless, safe to call anywhere).
/// Used by ``FileService`` for every read/write. This is a minimal line-based parser, not a
/// general YAML parser: only the `uid`, `tags` and `bookmarked` keys are recognized and any
/// other keys are ignored on parse and **dropped** on the next save. `tags` may be an inline
/// array (`[a, b]`) or a block list (`- a` lines). ``parse(_:)`` is designed as the exact
/// inverse of ``serialize(uid:tags:isBookmarked:body:)`` so round-tripping never alters the body.
///
/// `mcpnotes-server` bundles its own private copy of this parser; keep them in sync.
public struct FrontmatterParser {
    /// The fields extracted from a note file by ``FrontmatterParser/parse(_:)``.
    public struct ParseResult {
        /// The note's stable identity (frontmatter `uid`).
        public let uid: UUID
        /// Tags in file order; empty if the key is missing or empty.
        public let tags: [String]
        /// `true` only if the frontmatter contains exactly `bookmarked: true`.
        public let bookmarked: Bool
        /// Everything after the closing `---`, minus the single blank separator line.
        public let body: String
    }

    /// Unused — the API is entirely static.
    public init() {}

    /// Returns `nil` if the content has no valid frontmatter block.
    ///
    /// "Valid" means: the first line is `---` and the frontmatter contains a parsable
    /// `uid: <UUID>`. If there is no closing `---`, the whole remainder is treated as
    /// frontmatter and the body is empty. Lines are split on `\n` only.
    ///
    /// - Parameter content: The complete file contents.
    /// - Returns: The parsed fields, or `nil` if the file isn't a valid note.
    public static func parse(_ content: String) -> ParseResult? {
        let lines = content.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return nil }

        var closingIndex: Int?
        for i in 1..<lines.count {
            if lines[i].trimmingCharacters(in: .whitespaces) == "---" {
                closingIndex = i
                break
            }
        }

        let frontmatterLines: [String]
        let body: String
        if let end = closingIndex {
            frontmatterLines = Array(lines[1..<end])
            // `serialize` always inserts exactly one blank line between the closing
            // `---` and the body. Strip only that single separator line here so parse
            // is a true inverse of serialize — trimming *all* leading/trailing
            // newlines would silently drop blank lines the user intentionally typed
            // at the start/end of the body on the next external-change reload.
            var bodyLines = Array(lines[(end + 1)...])
            if bodyLines.first == "" {
                bodyLines.removeFirst()
            }
            body = bodyLines.joined(separator: "\n")
        } else {
            // No closing ---: treat entire remainder as frontmatter, body is empty.
            frontmatterLines = Array(lines[1...])
            body = ""
        }

        var uid: UUID?
        var tags: [String] = []
        var bookmarked = false
        var parsingBlockTags = false

        for line in frontmatterLines {
            if line.hasPrefix("uid:") {
                parsingBlockTags = false
                let value = line.dropFirst("uid:".count).trimmingCharacters(in: .whitespaces)
                uid = UUID(uuidString: String(value))
            } else if line.hasPrefix("tags:") {
                parsingBlockTags = false
                let value = line.dropFirst("tags:".count).trimmingCharacters(in: .whitespaces)
                if value.isEmpty {
                    parsingBlockTags = true
                } else {
                    tags = parseInlineArray(String(value))
                }
            } else if line.hasPrefix("bookmarked:") {
                parsingBlockTags = false
                let value = line.dropFirst("bookmarked:".count).trimmingCharacters(in: .whitespaces)
                bookmarked = value == "true"
            } else if parsingBlockTags {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("- ") {
                    let tag = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    if !tag.isEmpty { tags.append(tag) }
                } else if !trimmed.isEmpty {
                    parsingBlockTags = false
                }
            }
        }

        guard let uid else { return nil }
        return ParseResult(uid: uid, tags: tags, bookmarked: bookmarked, body: body)
    }

    /// Produces the full file contents for a note: frontmatter, one blank line, then the body.
    ///
    /// Tags are written as an inline array (`tags: []` when empty) without quoting or escaping,
    /// so tags containing commas or brackets won't round-trip. The `bookmarked: true` line is
    /// only emitted when `isBookmarked` is `true`.
    ///
    /// - Parameters:
    ///   - uid: The note's stable identity.
    ///   - tags: Tags in display order.
    ///   - isBookmarked: Whether to emit `bookmarked: true`.
    ///   - body: Markdown body, written verbatim.
    /// - Returns: The text to write to the `.md` file.
    public static func serialize(uid: UUID, tags: [String], isBookmarked: Bool = false, body: String) -> String {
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

    /// Parses `[a, b, c]` inline YAML array syntax.
    ///
    /// Splits on commas and trims whitespace; quotes are not interpreted. Returns `[]` if the
    /// value isn't bracketed.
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
