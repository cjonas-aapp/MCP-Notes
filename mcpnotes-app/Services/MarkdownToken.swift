import Foundation

/// A parsed syntax token: a range in the source string and its highlight style.
///
/// The platform-independent half of syntax highlighting: ``tokenize(_:codeFenceRanges:)`` turns
/// text into tokens using ``MarkdownPatterns``, and ``MarkdownHighlighter`` maps each ``Style``
/// to AppKit/UIKit text attributes. Shared by macOS and iOS; a `Sendable` value type.
public struct MarkdownToken: Sendable {
    /// Semantic highlight category; ``MarkdownHighlighter`` decides the actual attributes.
    public enum Style: Sendable {
        /// Entire heading line, including the marker.
        case headingText
        /// The `#` run plus the following space.
        case headingMarker
        /// Entire blockquote line.
        case blockquoteText
        /// The leading `> `.
        case blockquoteMarker
        /// Horizontal rule line.
        case hr
        /// A triple-backtick (```) fence line.
        case codeFenceMarker
        /// Lines inside a fenced code block (from ``MarkdownPatterns/codeFenceRanges(in:)``).
        case codeContent
        /// Bullet (`-`, `*`, `+`) or number (`1.`) marker.
        case listMarker
        /// The `[ ]` of an unchecked task item.
        case taskUnchecked
        /// The `[x]` of a checked task item.
        case taskChecked
        /// Opening or closing `**` / `__`.
        case boldMarker
        /// Text between bold markers.
        case boldContent
        /// Opening or closing `*` / `_`.
        case italicMarker
        /// Text between italic markers.
        case italicContent
        /// Entire `~~…~~` span, markers included.
        case strikethrough
        /// Entire inline-code span (background), backticks included.
        case inlineCodeBg
        /// Text between the backticks.
        case inlineCodeContent
        /// An inline-code backtick.
        case inlineCodeMarker
        /// Entire `[text](url)` link.
        case link
        /// Entire `[[wikilink]]` or `![[image]]` embed.
        case wikilink
        /// A bare `http(s)://` URL.
        case plainUrl
    }

    /// UTF-16 range in the source string (compatible with `NSTextStorage`).
    public var range: NSRange
    /// How the range should be styled.
    public var style: Style

    /// Creates a token.
    /// - Parameters:
    ///   - range: UTF-16 range in the source string.
    ///   - style: Highlight category.
    public init(range: NSRange, style: Style) {
        self.range = range
        self.style = style
    }

    /// Tokenizes a Markdown string into styled ranges.
    ///
    /// Emits line-level tokens first, then inline tokens. Tokens may overlap (e.g. a heading
    /// containing bold text, or inline patterns matching inside code blocks — they are not
    /// suppressed there); the highlighter applies them in array order, so later tokens win.
    ///
    /// - Parameters:
    ///   - string: The whole document text.
    ///   - codeFenceRanges: Content ranges of fenced code blocks, usually
    ///     `MarkdownPatterns.codeFenceRanges(in:).content`; each becomes a ``Style/codeContent`` token.
    /// - Returns: Tokens in emission order (not sorted by location).
    public static func tokenize(_ string: String, codeFenceRanges: [NSRange]) -> [MarkdownToken] {
        var tokens: [MarkdownToken] = []
        let nsStr = string as NSString
        let fullRange = NSRange(location: 0, length: nsStr.length)

        func add(_ range: NSRange, _ style: Style) {
            tokens.append(MarkdownToken(range: range, style: style))
        }

        // MARK: Line-level

        MarkdownPatterns.headingRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m else { return }
            add(m.range, .headingText)
            let hashRange = m.range(at: 1)
            if hashRange.location != NSNotFound {
                add(NSRange(location: hashRange.location, length: hashRange.length + 1), .headingMarker)
            }
        }

        MarkdownPatterns.blockquoteRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m else { return }
            add(m.range, .blockquoteText)
            add(NSRange(location: m.range.location, length: min(2, m.range.length)), .blockquoteMarker)
        }

        MarkdownPatterns.hrRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m else { return }
            add(m.range, .hr)
        }

        MarkdownPatterns.codeFenceRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m else { return }
            add(m.range, .codeFenceMarker)
        }

        for fenceRange in codeFenceRanges {
            add(fenceRange, .codeContent)
        }

        MarkdownPatterns.bulletRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m, m.numberOfRanges > 2 else { return }
            let sub = m.range(at: 2)
            guard sub.location != NSNotFound else { return }
            add(sub, .listMarker)
        }

        MarkdownPatterns.numberedRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m, m.numberOfRanges > 2 else { return }
            let sub = m.range(at: 2)
            guard sub.location != NSNotFound else { return }
            add(sub, .listMarker)
        }

        MarkdownPatterns.taskUncheckedRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m, m.numberOfRanges > 2 else { return }
            let sub = m.range(at: 2)
            guard sub.location != NSNotFound else { return }
            add(sub, .taskUnchecked)
        }

        MarkdownPatterns.taskCheckedRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m, m.numberOfRanges > 2 else { return }
            let sub = m.range(at: 2)
            guard sub.location != NSNotFound else { return }
            add(sub, .taskChecked)
        }

        // MARK: Inline

        MarkdownPatterns.boldRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m, m.numberOfRanges > 1, m.range.length > 4 else { return }
            add(NSRange(location: m.range.location, length: 2), .boldMarker)
            add(NSRange(location: NSMaxRange(m.range) - 2, length: 2), .boldMarker)
            let content = m.range(at: 1)
            if content.location != NSNotFound { add(content, .boldContent) }
        }

        MarkdownPatterns.boldUnderscoreRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m, m.numberOfRanges > 1, m.range.length > 4 else { return }
            add(NSRange(location: m.range.location, length: 2), .boldMarker)
            add(NSRange(location: NSMaxRange(m.range) - 2, length: 2), .boldMarker)
            let content = m.range(at: 1)
            if content.location != NSNotFound { add(content, .boldContent) }
        }

        MarkdownPatterns.italicRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m, m.numberOfRanges > 1, m.range.length > 2 else { return }
            add(NSRange(location: m.range.location, length: 1), .italicMarker)
            add(NSRange(location: NSMaxRange(m.range) - 1, length: 1), .italicMarker)
            let content = m.range(at: 1)
            if content.location != NSNotFound { add(content, .italicContent) }
        }

        MarkdownPatterns.italicUnderscoreRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m, m.numberOfRanges > 1, m.range.length > 2 else { return }
            add(NSRange(location: m.range.location, length: 1), .italicMarker)
            add(NSRange(location: NSMaxRange(m.range) - 1, length: 1), .italicMarker)
            let content = m.range(at: 1)
            if content.location != NSNotFound { add(content, .italicContent) }
        }

        MarkdownPatterns.strikeRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m else { return }
            add(m.range, .strikethrough)
        }

        MarkdownPatterns.inlineCodeRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m, m.numberOfRanges > 1 else { return }
            add(m.range, .inlineCodeBg)
            let content = m.range(at: 1)
            if content.location != NSNotFound { add(content, .inlineCodeContent) }
            add(NSRange(location: m.range.location, length: 1), .inlineCodeMarker)
            add(NSRange(location: NSMaxRange(m.range) - 1, length: 1), .inlineCodeMarker)
        }

        MarkdownPatterns.linkRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m else { return }
            add(m.range, .link)
        }

        MarkdownPatterns.wikilinkRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m else { return }
            add(m.range, .wikilink)
        }

        MarkdownPatterns.imageWikilinkRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m else { return }
            add(m.range, .wikilink)
        }

        MarkdownPatterns.plainUrlRx.enumerateMatches(in: string, range: fullRange) { m, _, _ in
            guard let m else { return }
            add(m.range, .plainUrl)
        }

        return tokens
    }
}
