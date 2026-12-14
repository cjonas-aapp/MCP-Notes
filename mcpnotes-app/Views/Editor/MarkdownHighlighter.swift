import SwiftUI
#if canImport(AppKit)
import AppKit
/// The platform font type (`NSFont` on macOS, `UIFont` on iOS).
typealias PlatformFont = NSFont
/// The platform color type (`NSColor` on macOS, `UIColor` on iOS).
typealias PlatformColor = NSColor
/// Italic symbolic trait under its platform-specific name (`.italic` on AppKit).
private let italicSymbolicTraits: NSFontDescriptor.SymbolicTraits = .italic
#elseif canImport(UIKit)
import UIKit
/// The platform font type (`NSFont` on macOS, `UIFont` on iOS).
typealias PlatformFont = UIFont
/// The platform color type (`NSColor` on macOS, `UIColor` on iOS).
typealias PlatformColor = UIColor
/// Italic symbolic trait under its platform-specific name (`.traitItalic` on UIKit).
private let italicSymbolicTraits: UIFontDescriptor.SymbolicTraits = .traitItalic

// AppKit-style semantic color names used by the shared highlighting logic below,
// so `applyHighlights` doesn't need per-platform branching.
/// AppKit-style semantic color names mapped onto their UIKit equivalents (iOS only), so the shared
/// highlighting code in ``MarkdownHighlighter`` compiles unchanged on both platforms.
extension UIColor {
    static var labelColor: UIColor { .label }
    static var secondaryLabelColor: UIColor { .secondaryLabel }
    static var tertiaryLabelColor: UIColor { .tertiaryLabel }
    static var quaternaryLabelColor: UIColor { .quaternaryLabel }
    static var separatorColor: UIColor { .separator }
    static var controlAccentColor: UIColor { .tintColor }
}
#endif

/// Applies TextKit 2 attributes for CommonMark + GFM syntax highlighting.
///
/// Cross-platform: used by both `MarkdownTextViewRepresentable+macOS.swift` (`NSTextView`) and
/// `MarkdownTextViewRepresentable+iOS.swift` (`UITextView`). Platform differences are absorbed by the
/// `PlatformFont`/`PlatformColor` typealiases and a `UIColor` extension that shims AppKit's semantic
/// color names, so the core highlighting logic has no per-platform branching.
///
/// Non-destructive for the text: colors (foreground/background) are applied as `NSTextLayoutManager`
/// rendering attributes. Fonts and strikethrough are written to `NSTextStorage` as attributes
/// because rendering attributes have no visual effect for them; the underlying string (and the
/// on-disk Markdown) is never modified. Every pass first resets colors, fonts, and strikethrough
/// for the whole document, then re-applies them per ``MarkdownToken``.
///
/// Call ``recomputeCodeFenceRanges(in:)`` after text changes and before ``applyHighlights(to:)`` so
/// tokenization skips inline syntax inside fenced code blocks.
struct MarkdownHighlighter {
    /// Ranges of fenced code block *content* (excluding the ``` marker lines); passed to the
    /// tokenizer so Markdown inside code blocks isn't highlighted.
    private(set) var codeFenceRanges: [NSRange] = []
    /// Full ranges including the opening and closing ``` marker lines. Used by the text views to
    /// draw code-block backgrounds and position the copy button.
    private(set) var codeFenceFullRanges: [NSRange] = []

    /// Recomputes ``codeFenceRanges`` and ``codeFenceFullRanges`` from the current text.
    /// - Parameter string: The full document text.
    mutating func recomputeCodeFenceRanges(in string: String) {
        let result = MarkdownPatterns.codeFenceRanges(in: string)
        codeFenceRanges = result.content
        codeFenceFullRanges = result.full
    }

#if canImport(AppKit)
    /// Re-highlights the entire document of a TextKit 2 `NSTextView` and marks it for redisplay.
    /// No-op if the view has no TextKit 2 layout manager or content storage.
    /// - Parameter textView: The editor's text view.
    func applyHighlights(to textView: NSTextView) {
        guard let layoutManager = textView.textLayoutManager,
              let contentStorage = textView.textContentStorage,
              let textStorage = contentStorage.textStorage else { return }

        applyHighlights(layoutManager: layoutManager, contentStorage: contentStorage, textStorage: textStorage)
        textView.needsDisplay = true
    }
#elseif canImport(UIKit)
    /// Re-highlights the entire document of a TextKit 2 `UITextView` and marks it for redisplay.
    /// No-op if the view has no TextKit 2 layout manager or `NSTextContentStorage`.
    /// - Parameter textView: The editor's text view.
    func applyHighlights(to textView: UITextView) {
        guard let layoutManager = textView.textLayoutManager,
              let contentStorage = layoutManager.textContentManager as? NSTextContentStorage,
              let textStorage = contentStorage.textStorage else { return }

        applyHighlights(layoutManager: layoutManager, contentStorage: contentStorage, textStorage: textStorage)
        textView.setNeedsDisplay()
    }
#endif

    /// Core highlighting logic, independent of the hosting text view type —
    /// operates only on TextKit 2 objects shared between AppKit and UIKit.
    ///
    /// Resets color rendering attributes, the base monospaced font, and strikethrough over the whole
    /// document, then tokenizes with ``MarkdownToken/tokenize(_:codeFenceRanges:)`` and applies a
    /// color and/or font per token style. Out-of-bounds ranges are skipped.
    ///
    /// - Parameters:
    ///   - layoutManager: Receives foreground/background rendering attributes.
    ///   - contentStorage: Converts `NSRange`s into `NSTextRange`s.
    ///   - textStorage: Receives font and strikethrough attributes.
    private func applyHighlights(
        layoutManager: NSTextLayoutManager,
        contentStorage: NSTextContentStorage,
        textStorage: NSTextStorage
    ) {
        let str = textStorage.string
        let nsStr = str as NSString
        let fullRange = NSRange(location: 0, length: nsStr.length)
        let docRange = layoutManager.documentRange
        let monoFont = PlatformFont.monospacedSystemFont(ofSize: PlatformFont.systemFontSize, weight: .regular)
        let boldFont = PlatformFont.monospacedSystemFont(ofSize: PlatformFont.systemFontSize, weight: .bold)
#if canImport(AppKit)
        let italicDescriptor = monoFont.fontDescriptor.withSymbolicTraits(italicSymbolicTraits)
#elseif canImport(UIKit)
        let italicDescriptor = monoFont.fontDescriptor.withSymbolicTraits(italicSymbolicTraits) ?? monoFont.fontDescriptor
#endif
        let italicFont = PlatformFont(descriptor: italicDescriptor, size: monoFont.pointSize) ?? monoFont

        for key: NSAttributedString.Key in [.foregroundColor, .backgroundColor] {
            layoutManager.removeRenderingAttribute(key, for: docRange)
        }
        // Font and strikethrough must go through textStorage — addRenderingAttribute has no visual effect for these.
        textStorage.addAttribute(.font, value: monoFont, range: fullRange)
        textStorage.removeAttribute(.strikethroughStyle, range: fullRange)

        func tr(_ r: NSRange) -> NSTextRange? {
            guard r.location != NSNotFound, r.length >= 0,
                  r.location + r.length <= nsStr.length else { return nil }
            let base = contentStorage.documentRange.location
            guard let s = contentStorage.location(base, offsetBy: r.location),
                  let e = contentStorage.location(s, offsetBy: r.length) else { return nil }
            return NSTextRange(location: s, end: e)
        }

        func addFg(_ color: PlatformColor, _ r: NSRange) {
            guard let range = tr(r) else { return }
            layoutManager.addRenderingAttribute(.foregroundColor, value: color, for: range)
        }

        func addBg(_ color: PlatformColor, _ r: NSRange) {
            guard let range = tr(r) else { return }
            layoutManager.addRenderingAttribute(.backgroundColor, value: color, for: range)
        }

        func setFont(_ font: PlatformFont, _ r: NSRange) {
            guard r.location != NSNotFound, r.length > 0,
                  r.location + r.length <= nsStr.length else { return }
            textStorage.addAttribute(.font, value: font, range: r)
        }

        for token in MarkdownToken.tokenize(str, codeFenceRanges: codeFenceRanges) {
            switch token.style {
            case .headingText:
                addFg(.systemBlue, token.range)
                setFont(boldFont, token.range)
            case .headingMarker:
                addFg(.tertiaryLabelColor, token.range)
                setFont(monoFont, token.range)
            case .blockquoteText:
                addFg(.secondaryLabelColor, token.range)
            case .blockquoteMarker:
                addFg(.systemOrange.withAlphaComponent(0.7), token.range)
            case .hr:
                addFg(.separatorColor, token.range)
            case .codeFenceMarker:
                addFg(.tertiaryLabelColor, token.range)
            case .codeContent:
                addFg(.labelColor, token.range)
                setFont(monoFont, token.range)
            case .listMarker:
                addFg(.tertiaryLabelColor, token.range)
            case .taskUnchecked:
                addFg(.systemOrange, token.range)
            case .taskChecked:
                addFg(.labelColor, token.range)
            case .boldMarker:
                addFg(.quaternaryLabelColor, token.range)
            case .boldContent:
                setFont(boldFont, token.range)
            case .italicMarker:
                addFg(.quaternaryLabelColor, token.range)
            case .italicContent:
                setFont(italicFont, token.range)
            case .strikethrough:
                addFg(.secondaryLabelColor, token.range)
                let r = token.range
                guard r.location != NSNotFound, r.length > 0,
                      r.location + r.length <= nsStr.length else { break }
                textStorage.addAttribute(.strikethroughStyle, value: NSNumber(value: NSUnderlineStyle.single.rawValue), range: r)
            case .inlineCodeBg:
                addBg(.systemGray.withAlphaComponent(0.10), token.range)
            case .inlineCodeContent:
                addFg(.labelColor, token.range)
                setFont(monoFont, token.range)
            case .inlineCodeMarker:
                addFg(.tertiaryLabelColor, token.range)
            case .link:
                addFg(.controlAccentColor, token.range)
            case .wikilink:
                addFg(.controlAccentColor, token.range)
            case .plainUrl:
                addFg(.controlAccentColor, token.range)
            }
        }
    }
}
