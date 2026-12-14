import Foundation

/// Compiled NSRegularExpression patterns for CommonMark + GFM syntax.
///
/// Patterns are compiled once as `static let` and shared across the app target.
/// Platform-specific rendering (AppKit/UIKit) lives in ``MarkdownHighlighter`` and the
/// `MarkdownTextView` implementations.
///
/// Service layer, Foundation only, shared by macOS and iOS. Consumers: ``MarkdownToken``
/// (syntax highlighting), both `MarkdownTextViewRepresentable` implementations (link/wikilink
/// hit-testing, inline image previews), `ImportSettingsView`, ``NoteIndexer`` (RAG chunking via
/// ``stripMarkdown(_:)``), and ``NoteMetadata``/``SnippetBuilder`` (sidebar previews/snippets).
/// The `try!` initializers are safe because the patterns are compile-time constants. All
/// line-level patterns use `.anchorsMatchLines`, so `^`/`$` match per line.
public struct MarkdownPatterns {
    /// ATX heading line (`# …` to `###### …`). Group 1: the `#` run.
    public static let headingRx = try! NSRegularExpression(
        pattern: #"^(#{1,6}) .*$"#, options: .anchorsMatchLines)
    /// Blockquote line starting with `> ` (single level).
    public static let blockquoteRx = try! NSRegularExpression(
        pattern: #"^> .*$"#, options: .anchorsMatchLines)
    /// Horizontal rule: a line of 3+ `-`, `*` or `_`.
    public static let hrRx = try! NSRegularExpression(
        pattern: #"^[-*_]{3,}\s*$"#, options: .anchorsMatchLines)
    /// A code-fence marker line (triple-backtick (```) plus optional info string).
    public static let codeFenceRx = try! NSRegularExpression(
        pattern: #"^```[^\n]*$"#, options: .anchorsMatchLines)
    /// Bullet list item. Group 1: indentation, group 2: the marker (`-`, `*`, `+`).
    public static let bulletRx = try! NSRegularExpression(
        pattern: #"^(\s*)([-*+]) "#, options: .anchorsMatchLines)
    /// Numbered list item. Group 1: indentation, group 2: the number with its `.`.
    public static let numberedRx = try! NSRegularExpression(
        pattern: #"^(\s*)(\d+\.) "#, options: .anchorsMatchLines)
    /// Unchecked task item `- [ ] `. Group 2: the `[ ]` box.
    public static let taskUncheckedRx = try! NSRegularExpression(
        pattern: #"^(\s*- )(\[ \]) "#, options: .anchorsMatchLines)
    /// Checked task item `- [x] ` (case-insensitive). Group 2: the `[x]` box.
    public static let taskCheckedRx = try! NSRegularExpression(
        pattern: #"^(\s*- )(\[x\]) "#, options: [.anchorsMatchLines, .caseInsensitive])
    /// `**bold**` within a line. Group 1: content.
    public static let boldRx = try! NSRegularExpression(
        pattern: #"\*\*([^*\n]+)\*\*"#)
    /// `__bold__` within a line. Group 1: content.
    public static let boldUnderscoreRx = try! NSRegularExpression(
        pattern: #"__([^_\n]+)__"#)
    /// `*italic*` (single asterisks, not part of `**`). Group 1: content.
    public static let italicRx = try! NSRegularExpression(
        pattern: #"(?<!\*)\*(?!\*)([^*\n]+)(?<!\*)\*(?!\*)"#)
    /// `_italic_` (single underscores, not part of `__`). Group 1: content.
    public static let italicUnderscoreRx = try! NSRegularExpression(
        pattern: #"(?<!_)_(?!_)([^_\n]+)(?<!_)_(?!_)"#)
    /// `~~strikethrough~~` (GFM). Group 1: content.
    public static let strikeRx = try! NSRegularExpression(
        pattern: #"~~([^~\n]+)~~"#)
    /// Inline code delimited by single backticks. Group 1: content.
    public static let inlineCodeRx = try! NSRegularExpression(
        pattern: #"`([^`\n]+)`"#)
    /// `[text](url)` link. Group 1: the URL.
    public static let linkRx = try! NSRegularExpression(
        pattern: #"\[[^\]\n]+\]\(([^)\n]+)\)"#)
    /// `[[Note name]]` wikilink — excluding `![[…]]` embeds. Whole match includes the brackets.
    public static let wikilinkRx = try! NSRegularExpression(
        pattern: #"(?<!!)\[\[[^\]\n]+\]\]"#)
    /// Matches bare https?:// URLs not already inside a markdown link (...)
    public static let plainUrlRx = try! NSRegularExpression(
        pattern: #"(?<!\()https?://[^\s\])\n'"<>]+"#)
    /// `![[image.png]]` embed of an image file (png/jpg/jpeg/gif/webp/tiff/bmp, case-insensitive);
    /// rendered as an inline preview by the editors. Group 1: the extension.
    public static let imageWikilinkRx = try! NSRegularExpression(
        pattern: #"!\[\[[^\]\n]+\.(png|jpg|jpeg|gif|webp|tiff|bmp)\]\]"#,
        options: .caseInsensitive)

    /// Strips Markdown syntax down to plain text (headings, emphasis, links, code fences, etc.).
    /// Used both for RAG chunking (macOS) and for search-result snippet previews (shared UI).
    ///
    /// Keeps the text content of code, emphasis, links and wikilinks; removes images, fence
    /// lines, heading/quote/task markers, horizontal rules and HTML tags. Line structure is
    /// preserved (callers flatten it themselves). Regex-based and approximate — not a CommonMark
    /// renderer.
    ///
    /// - Parameter text: Markdown source.
    /// - Returns: Plain text.
    public static func stripMarkdown(_ text: String) -> String {
        var s = text
        // Code fence markers — keep code content, remove ``` lines
        s = s.replacing(/(?m)^```[^\n]*$/, with: "")
        // Inline code — keep content, remove backticks
        s = s.replacing(/`([^`\n]+)`/) { $0.output.1 }
        s = s.replacing(/`/, with: "")
        // ATX headings
        s = s.replacing(#/(?m)^#{1,6} /#, with: "")
        // Task list markers - [ ] / - [x]
        s = s.replacing(#/(?m)^- \[[ xX]\] /#, with: "")
        // Bold **text** / __text__
        s = s.replacing(/\*\*([^*\n]+)\*\*/) { $0.output.1 }
        s = s.replacing(/__([^_\n]+)__/) { $0.output.1 }
        // Italic *text* / _text_
        s = s.replacing(/\*([^*\n]+)\*/) { $0.output.1 }
        s = s.replacing(/_([^_\n]+)_/) { $0.output.1 }
        // Strikethrough ~~text~~
        s = s.replacing(/~~([^~\n]+)~~/) { $0.output.1 }
        // Images — remove entirely
        s = s.replacing(/!\[[^\]]*\]\([^)]*\)/, with: "")
        // Markdown links [text](url) → text
        s = s.replacing(/\[([^\]]+)\]\([^)]*\)/) { $0.output.1 }
        // Wikilinks [[Name]] → Name
        s = s.replacing(/\[\[([^\]]+)\]\]/) { $0.output.1 }
        // Blockquotes
        s = s.replacing(/(?m)^> ?/, with: "")
        // Horizontal rules
        s = s.replacing(/(?m)^[-*_]{3,}\s*$/, with: "")
        // HTML tags
        s = s.replacing(/<[^>]+>/, with: "")
        return s
    }

    /// Returns code fence content ranges and full (including ``` lines) ranges for a string.
    ///
    /// Fences are paired in order of appearance (any line starting with triple-backtick (```) toggles);
    /// an unclosed fence extends to the end of the string. Used by ``MarkdownHighlighter`` for
    /// code-block styling and backgrounds.
    ///
    /// - Parameter string: The whole document text.
    /// - Returns: `content` — the lines between the fences; `full` — the block including both
    ///   fence lines. Both are UTF-16 `NSRange`s in document order.
    public static func codeFenceRanges(in string: String) -> (content: [NSRange], full: [NSRange]) {
        var contentRanges: [NSRange] = []
        var fullRanges: [NSRange] = []
        var fenceOpen: (start: Int, contentStart: Int)? = nil
        let nsStr = string as NSString
        nsStr.enumerateSubstrings(
            in: NSRange(location: 0, length: nsStr.length),
            options: .byLines
        ) { sub, _, enclosing, _ in
            guard let sub else { return }
            if sub.hasPrefix("```") {
                if let open = fenceOpen {
                    contentRanges.append(NSRange(location: open.contentStart, length: enclosing.location - open.contentStart))
                    fullRanges.append(NSRange(location: open.start, length: NSMaxRange(enclosing) - open.start))
                    fenceOpen = nil
                } else {
                    fenceOpen = (start: enclosing.location, contentStart: NSMaxRange(enclosing))
                }
            }
        }
        if let open = fenceOpen {
            let len = nsStr.length
            contentRanges.append(NSRange(location: open.contentStart, length: len - open.contentStart))
            fullRanges.append(NSRange(location: open.start, length: len - open.start))
        }
        return (contentRanges, fullRanges)
    }
}
