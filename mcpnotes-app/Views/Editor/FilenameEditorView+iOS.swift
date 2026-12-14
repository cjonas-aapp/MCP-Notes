import SwiftUI
import UIKit

/// Displays and edits the note's filename, including rename validation and wikilink-cascade feedback.
///
/// The first row of ``FrontmatterView``, which is hosted as a scrolling header inside the note body's
/// `UITextView` (see ``MarkdownTextViewRepresentable``).
///
/// **Platform:** iOS only (iPhone and iPad). This file and `FilenameEditorView+macOS.swift` are
/// mutually exclusive via platform filters in `project.pbxproj` and declare the same struct name and
/// public interface, so ``FrontmatterView`` uses it without platform checks.
///
/// Touch-first layout: 44pt-minimum Cancel/Apply tap targets (there is no hardware Escape key to
/// rely on), and the whole name is selected when editing begins so retyping doesn't require manual
/// deletion. Editing starts as soon as the cursor is placed in the field — there is no separate edit
/// button. Return applies the rename when ``canApply`` is `true`, otherwise it cancels the edit.
///
/// While a rename is in progress (``isRenamingInProgress``) or its result is being shown
/// (``wikilinkRenameCount`` non-`nil`) the field is disabled and editing actions are ignored.
struct FilenameEditorView: View {
    /// The note's current, committed filename (without extension). Used to revert the draft and to
    /// detect a no-op rename.
    let filename: String
    /// The in-progress filename text bound to the text field. Owned by the parent so the rename
    /// action can read it.
    @Binding var draftFilename: String
    /// Whether the user is currently editing the filename. Gates the Cancel/Apply buttons.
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
    /// SwiftUI focus state of the text field. Unreliable in this nested-hosting setup — see
    /// ``beginEditingIfNeeded()``.
    @FocusState private var isFilenameFocused: Bool
    /// Text selection of the field; set to the whole draft by ``selectAll()`` when editing begins.
    @State private var filenameSelection: TextSelection?

    /// Selects the entire draft filename in the text field.
    private func selectAll() {
        filenameSelection = TextSelection(range: draftFilename.startIndex..<draftFilename.endIndex)
    }

    // Not triggered from `onChange(of: isFilenameFocused)` alone: this TextField is hosted via
    // UIHostingController inside a UITextView (the note body's own text container), and that
    // nested-first-responder setup on iOS leaves `isFilenameFocused` unreliable — on iPhone it can
    // stay stuck at false even while the field visibly has the caret and keyboard, so the
    // Cancel/Apply buttons (gated on `isEditingFilename`) never appeared. A tap gesture is plain
    // UIKit gesture routing, unaffected by that broken SwiftUI focus plumbing, so it's used as the
    // primary "editing started" signal instead. Guarded to fire only once per edit session so a
    // later tap to reposition the cursor doesn't re-select all the text.
    /// Enters edit mode and selects the whole filename, once per edit session.
    ///
    /// Triggered primarily by a tap gesture on the field (with focus changes as a secondary signal),
    /// because `@FocusState` is unreliable for this nested-hosted field. No-op unless idle and not
    /// already editing.
    private func beginEditingIfNeeded() {
        guard isIdle, !isEditingFilename else { return }
        isEditingFilename = true
        selectAll()
    }

    /// Reverts the draft to ``filename``, leaves edit mode, and dismisses the keyboard.
    ///
    /// The first-responder resignation is sent through the responder chain on the next run-loop turn
    /// (see inline comments). No-op while a rename is running or its result is shown.
    private func cancelEdit() {
        guard isIdle else { return }
        draftFilename = filename
        isEditingFilename = false
        isFilenameFocused = false
        // `isFilenameFocused = false` alone doesn't reliably resign the real UITextField here —
        // same nested-hosting FocusState breakage as `beginEditingIfNeeded()` above, just in the
        // write direction. Resigning via the responder chain directly is what actually dismisses
        // the caret/keyboard.
        //
        // Deferred to the next run loop turn: the same tap that hits this Cancel button can also
        // be seen by the underlying note-body UITextView's own tap-to-place-cursor recognizer
        // (another symptom of the header's UIHostingController not being a proper child view
        // controller — see the nested-hosting FocusState memory note), which grabs first responder
        // for the body right after we resign the filename field, landing the cursor there instead
        // of dismissing the keyboard entirely. Resigning after that recognition has settled hits
        // whatever actually ended up first responder, so the keyboard closes for good.
        DispatchQueue.main.async {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            TextField("", text: $draftFilename, selection: $filenameSelection)
                .textFieldStyle(.plain)
                .font(.title3.bold())
                .disabled(!isIdle)
                .focused($isFilenameFocused)
                .onSubmit { if canApply { onApplyRename() } else { cancelEdit() } }
                .simultaneousGesture(TapGesture().onEnded { beginEditingIfNeeded() })
                .onChange(of: isFilenameFocused) { _, focused in
                    guard focused else { return }
                    beginEditingIfNeeded()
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
            } else if isEditingFilename {
                if hasConflict {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                }

                Button(action: cancelEdit) {
                    Image(systemName: "xmark.circle.fill")
                        .imageScale(.large)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                Button(action: onApplyRename) {
                    Image(systemName: "checkmark.circle.fill")
                        .imageScale(.large)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .disabled(!canApply)
                .foregroundStyle(canApply ? Color.accentColor : Color.secondary)
            }
        }
    }
}
