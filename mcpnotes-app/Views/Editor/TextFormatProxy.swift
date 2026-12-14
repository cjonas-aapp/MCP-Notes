/// Routes formatting actions from the editor toolbar to the active text view.
///
/// Decouples ``NoteEditorView`` (which owns the toolbar) from ``MarkdownTextViewRepresentable``: the
/// proxy is a plain closure holder with no AppKit/UIKit types. Each platform's representable
/// (`NSTextView` on macOS, `UITextView` on iOS) registers its handlers once when its text view is
/// created (`makeNSView`/`makeUIView`); toolbar buttons then call the `apply…`/``insertText(_:)``
/// methods. The handlers are cursor-aware and handle multi-line selections. Calls made before
/// registration (or after the text view is gone — handlers capture it weakly) are silently ignored.
/// Shared by macOS and iOS.
final class TextFormatProxy {
    /// Wraps the selection (each non-empty line separately if multi-line), or the current line when
    /// nothing is selected, in an opening and closing marker.
    private var wrapHandler: ((_ open: String, _ close: String) -> Void)?
    /// Prepends a line prefix (e.g. a list marker) to every non-empty selected line; on an empty
    /// line with no selection, inserts the prefix and places the caret after it.
    private var prefixHandler: ((_ prefix: String) -> Void)?
    /// Single-line selection → inline code; multi-line selection or no selection (current line)
    /// → fenced code block.
    private var codeHandler: (() -> Void)?
    /// Inserts literal text at the cursor, replacing any selection.
    private var insertTextHandler: ((_ text: String) -> Void)?

    /// Installs the handlers of the active text view, replacing any previously registered ones.
    ///
    /// - Parameters:
    ///   - wrap: Wraps the selection in `open`/`close` markers.
    ///   - prefix: Applies a line prefix to the selected lines.
    ///   - code: Applies code formatting to the selection.
    ///   - insert: Inserts text at the cursor.
    func register(
        wrap: @escaping (_ open: String, _ close: String) -> Void,
        prefix: @escaping (_ prefix: String) -> Void,
        code: @escaping () -> Void,
        insert: @escaping (_ text: String) -> Void
    ) {
        wrapHandler = wrap
        prefixHandler = prefix
        codeHandler = code
        insertTextHandler = insert
    }

    /// Wraps the current selection — or the current line if nothing is selected — in inline markers
    /// (e.g. `**`/`**` for bold). Multi-line selections are wrapped line by line.
    /// - Parameters:
    ///   - open: Marker inserted before the selection.
    ///   - close: Marker inserted after the selection.
    func applyWrap(_ open: String, _ close: String) {
        wrapHandler?(open, close)
    }

    /// Applies a line-level prefix (e.g. `- `, `1. `) to the selected lines. Does not toggle — an
    /// existing prefix is not removed.
    /// - Parameter prefix: The Markdown line prefix.
    func applyPrefix(_ prefix: String) {
        prefixHandler?(prefix)
    }

    /// Applies code formatting: inline code for a single-line selection, a fenced code block for a
    /// multi-line selection or (with no selection) around the current line.
    func applyCode() {
        codeHandler?()
    }

    /// Inserts text at the cursor (used e.g. for wikilinks chosen in ``WikilinkPickerView``).
    /// - Parameter text: The text to insert.
    func insertText(_ text: String) {
        insertTextHandler?(text)
    }
}
