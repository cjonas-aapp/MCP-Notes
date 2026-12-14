import SwiftUI

/// Markdown editor with CommonMark + GFM syntax highlighting.
///
/// Thin, platform-agnostic SwiftUI wrapper around ``MarkdownTextViewRepresentable``, used by
/// ``NoteEditorView``. The representable is backed by a TextKit 2 `NSTextView` on macOS and a
/// `UITextView` on iOS (two mutually exclusive, platform-filtered files sharing one interface), so
/// this view needs no platform checks. Highlighting is done by ``MarkdownHighlighter``.
///
/// The ``header`` (a ``FrontmatterView``) is not stacked above the editor: it is embedded inside the
/// text view's document, with space reserved above the first line (exclusion path on macOS,
/// `textContainerInset.top` on iOS), so it scrolls with the note body.
/// Clicking/tapping a `[[wikilink]]` is reported through ``onWikilinkTapped``; Markdown links and
/// plain URLs are opened by the text view itself.
struct MarkdownEditorView: View {
    /// The note's Markdown body (without frontmatter).
    @Binding var text: String
    /// Called after every user edit to the text (used to schedule autosave).
    var onTextChanged: () -> Void
    /// Called with the target note name when a `[[wikilink]]` is clicked/tapped.
    var onWikilinkTapped: ((String) -> Void)? = nil
    /// Notes folder, used to resolve and store images for inline `![[filename]]` previews and pasted images.
    var notesDirectoryURL: URL? = nil
    /// Proxy the toolbar uses to apply formatting to the text view.
    var formatProxy: TextFormatProxy? = nil
    /// Filename/tags header hosted inside the text view's scrolling document.
    var header: FrontmatterView

    var body: some View {
        MarkdownTextViewRepresentable(
            text: $text,
            onTextChanged: onTextChanged,
            onWikilinkTapped: onWikilinkTapped,
            notesDirectoryURL: notesDirectoryURL,
            formatProxy: formatProxy,
            header: header
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel("Note content")
    }
}
