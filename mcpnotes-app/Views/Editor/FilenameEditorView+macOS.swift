import SwiftUI

/// Displays and edits the note's filename, including rename validation and wikilink-cascade feedback.
///
/// The first row of ``FrontmatterView``, which is hosted as a scrolling header inside the note body's
/// `NSTextView` (see ``MarkdownTextViewRepresentable``).
///
/// **Platform:** macOS only. This file and `FilenameEditorView+iOS.swift` are mutually exclusive via
/// platform filters in `project.pbxproj` and declare the same struct name and public interface, so
/// ``FrontmatterView`` uses it without platform checks.
///
/// The field is always directly editable — placing the cursor in it starts an edit
/// (``isEditingFilename`` mirrors the field's focus). Enter applies the rename if `canApply` is
/// `true` and otherwise reverts; Escape or losing focus without Enter reverts the draft. A conflict
/// with another note's filename shows a warning icon and a red underline. While a rename is in
/// progress or its result is shown, the field is disabled.
struct FilenameEditorView: View {
    /// The note's current, committed filename (without extension). Used to revert the draft and to
    /// detect a no-op rename.
    let filename: String
    /// The in-progress filename text bound to the text field. Owned by the parent so the rename
    /// action can read it.
    @Binding var draftFilename: String
    /// Whether the user is currently editing the filename; kept in sync with the field's focus.
    @Binding var isEditingFilename: Bool
    /// `true` while the rename (including the wikilink cascade) is running; shows a spinner and
    /// disables the field.
    let isRenamingInProgress: Bool
    /// Number of wikilinks rewritten by the last rename, shown as transient feedback; `nil` when no
    /// result is being displayed.
    let wikilinkRenameCount: Int?
    /// Filenames of all other notes, used for case-insensitive conflict detection.
    let otherFilenames: [String]
    /// Called to commit the rename of the note to ``draftFilename``.
    var onApplyRename: () -> Void

    /// The draft with leading/trailing whitespace removed.
    private var trimmed: String { draftFilename.trimmingCharacters(in: .whitespaces) }
    /// Validation result for the draft according to ``NoteFilenameValidator``.
    private var validation: NoteFilenameValidator.ValidationResult { NoteFilenameValidator.validate(draftFilename) }
    /// `true` when the draft is valid but case-insensitively matches another note's filename.
    private var hasConflict: Bool {
        validation == .valid && otherFilenames.contains { $0.lowercased() == trimmed.lowercased() }
    }
    /// `true` when the draft is empty; drives the red underline together with ``hasConflict``.
    private var isEmpty: Bool { validation == .empty }
    /// Whether the draft can be committed: valid, conflict-free, and different from ``filename``.
    private var canApply: Bool { validation == .valid && !hasConflict && trimmed != filename }
    /// `true` when no rename is running and no rename result is being shown; editing is only allowed then.
    private var isIdle: Bool { !isRenamingInProgress && wikilinkRenameCount == nil }
    /// Focus state of the text field; drives ``isEditingFilename`` and reverts the draft on blur.
    @FocusState private var isFilenameFocused: Bool

    /// Resets ``draftFilename`` to the committed ``filename``. No-op unless idle.
    private func revertDraft() {
        guard isIdle else { return }
        draftFilename = filename
    }

    var body: some View {
        HStack(spacing: 6) {
            TextField("", text: $draftFilename)
                .textFieldStyle(.plain)
                .font(.title3.bold())
                .disabled(!isIdle)
                .focused($isFilenameFocused)
                .onSubmit { if canApply { onApplyRename() } else { revertDraft() } }
                .onKeyPress(.escape) {
                    revertDraft()
                    isFilenameFocused = false
                    return .handled
                }
                .onChange(of: isFilenameFocused) { _, focused in
                    isEditingFilename = focused
                    guard !focused else { return }
                    revertDraft()
                }
                .overlay(alignment: .bottom) {
                    if hasConflict || isEmpty {
                        Rectangle()
                            .fill(Color.red)
                            .frame(height: 1.5)
                    }
                }

            if isRenamingInProgress {
                ProgressView()
                    .controlSize(.small)
            } else if let count = wikilinkRenameCount {
                Text(count == 0
                     ? String(localized: "No wikilinks updated")
                     : count == 1
                        ? String(localized: "1 wikilink updated")
                        : String(localized: "\(count) wikilinks updated"))
                    .foregroundStyle(.secondary)
            } else if hasConflict {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .help(String(localized: "A note with this filename already exists"))
            }
        }
    }
}
