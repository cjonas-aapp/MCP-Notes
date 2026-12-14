import SwiftUI

/// Editable header showing the note's filename and YAML frontmatter tags.
///
/// Composes ``FilenameEditorView`` (rename with wikilink-cascade feedback) and ``TagsEditorView``.
/// It is not laid out as a sibling above the editor: ``NoteEditorView`` builds it and passes it as
/// the `header` of ``MarkdownEditorView``, and ``MarkdownTextViewRepresentable`` hosts it as a
/// subview inside the text view's document (`NSHostingView` on macOS, a child `UIHostingController`
/// on iOS). The text container reserves the header's live height — via an exclusion path on macOS
/// and via `textContainerInset.top` on iOS — so the header scrolls together with the note body.
/// Shared by macOS and iOS.
///
/// All state is owned by ``NoteEditorView``/``EditorViewModel``; this view only binds to it and
/// forwards user actions through the callbacks.
struct FrontmatterView: View {
    /// The note's committed filename (without extension).
    let filename: String
    /// In-progress filename edit; see ``FilenameEditorView``.
    @Binding var draftFilename: String
    /// Whether the filename field is in edit mode.
    @Binding var isEditingFilename: Bool
    /// `true` while a rename and its wikilink cascade are running.
    let isRenamingInProgress: Bool
    /// Number of wikilinks updated by the last rename, or `nil` when no result is shown.
    let wikilinkRenameCount: Int?
    /// Filenames of all other notes, for rename conflict detection.
    let otherFilenames: [String]
    /// The note's tags, edited in place by ``TagsEditorView``.
    @Binding var tags: [String]
    /// Every tag in use across all notes, offered as autocomplete suggestions.
    let allTags: [String]
    /// Called after ``tags`` was modified so the owner can persist the change.
    var onTagsChanged: () -> Void
    /// Called to commit the rename to ``draftFilename``.
    var onApplyRename: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FilenameEditorView(
                filename: filename,
                draftFilename: $draftFilename,
                isEditingFilename: $isEditingFilename,
                isRenamingInProgress: isRenamingInProgress,
                wikilinkRenameCount: wikilinkRenameCount,
                otherFilenames: otherFilenames,
                onApplyRename: onApplyRename
            )

            Divider()

            TagsEditorView(tags: $tags, allTags: allTags, onChange: onTagsChanged)
        }
        .font(.callout)
        .padding()
        .background(.background)
    }
}
