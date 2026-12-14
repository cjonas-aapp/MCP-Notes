import Foundation

/// Builds a highlighted-context snippet around a search match inside a note's body.
///
/// Pure string logic (no SwiftUI dependency) so it can run wherever a note's full body is
/// transiently available — e.g. ``NoteStore/searchNoteBodies(query:in:)``, where body is
/// read from disk one note at a time and discarded right after this call. The resulting
/// ``Match`` is handed to `NoteListItemView`, which renders it with the match bolded, so the
/// sidebar row never needs the body itself. Shared by macOS and iOS; stateless.
public struct SnippetBuilder {
    /// A snippet split into three parts so the UI can emphasize the matched text.
    public struct Match: Sendable {
        /// Context preceding the match; prefixed with `…` when text was cut off at the start.
        public let before: String
        /// The matched text, in its original casing (not the query's casing).
        public let match: String
        /// Context following the match; suffixed with `…` when text was cut off at the end.
        public let after: String
    }

    /// Strips markdown from `text`, locates the first case-insensitive occurrence of `query`,
    /// and returns up to ~120 stripped characters of context around it (±40 chars before the
    /// match). Returns `nil` if `query` doesn't occur in the stripped text.
    ///
    /// The stripped text is flattened to a single line (lines trimmed, empty lines dropped,
    /// joined with spaces) before searching, the same normalization as
    /// ``NoteMetadata/makePreview(from:maxLength:)``.
    ///
    /// - Parameters:
    ///   - text: Raw Markdown body.
    ///   - query: Search string; an empty query always returns `nil`.
    /// - Returns: The snippet split around the first match, or `nil` if there is none.
    public static func match(in text: String, query: String) -> Match? {
        guard !query.isEmpty else { return nil }
        let stripped = MarkdownPatterns.stripMarkdown(text)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let lowerStripped = stripped.lowercased()
        let lowerQuery = query.lowercased()
        guard let matchRange = lowerStripped.range(of: lowerQuery) else { return nil }

        let matchOffset = lowerStripped.distance(from: lowerStripped.startIndex, to: matchRange.lowerBound)
        let matchLength = lowerQuery.count
        let startOffset = max(0, matchOffset - 40)
        let endOffset = min(stripped.count, startOffset + 120)

        let startIndex = stripped.index(stripped.startIndex, offsetBy: startOffset)
        let matchStart = stripped.index(stripped.startIndex, offsetBy: matchOffset)
        let matchEnd = stripped.index(matchStart, offsetBy: matchLength)
        let endIndex = stripped.index(stripped.startIndex, offsetBy: endOffset)

        let before = (startOffset > 0 ? "…" : "") + String(stripped[startIndex..<matchStart])
        let match = String(stripped[matchStart..<matchEnd])
        let after = String(stripped[matchEnd..<endIndex]) + (endOffset < stripped.count ? "…" : "")
        return Match(before: before, match: match, after: after)
    }
}
