import SwiftUI

/// Detail pane that loads, edits, and autosaves a single note.
///
/// Shown by `ContentView` for the selected note and by the standalone-note `WindowGroup(for: UUID.self)`.
/// Hosts ``MarkdownEditorView`` with a ``FrontmatterView`` header (filename rename + tags) and the
/// editor toolbar (back/forward navigation, formatting via ``TextFormatProxy``, wikilink insertion
/// via ``WikilinkPickerView``, delete, bookmark, share). Shared by macOS and iOS.
///
/// ## Lifecycle and identity
/// Takes only ``NoteMetadata``; the full note body is loaded from disk via
/// ``NoteStore/loadFullNote(_:)`` in `.task(id:)`. Both call sites apply `.id(note.id)`, so switching
/// to a different note tears down this view and its `@State` ``EditorViewModel`` rather than reusing
/// them — that is what releases the previous note's body. `onChange(of: noteMetadata)` therefore only
/// fires for external changes to the *same* note.
///
/// ## Saving
/// Body/tag edits call ``EditorViewModel/scheduleAutosave()`` (1 s debounce). The save closure looks
/// the note up fresh in ``NoteStore/notes`` by id so a rename between edits is reflected in the saved
/// `fileURL`/`filename`, then writes through ``NoteStore/updateNote(_:)``. Pending saves are flushed
/// before a rename and on disappear, and cancelled before deletion.
struct NoteEditorView: View {
    /// The single source of truth for all notes.
    @Environment(NoteStore.self) private var store
    /// Metadata of the note being edited. Updates for the same note arrive when it changes on disk.
    let noteMetadata: NoteMetadata

    /// Editor state (body, tags, dirty flag) and the autosave task for this note.
    @State private var viewModel = EditorViewModel()
    /// Whether the delete confirmation dialog is shown.
    @State private var showDeleteConfirmation = false
    /// Bridge from toolbar buttons to the platform text view's formatting handlers.
    @State private var formatProxy = TextFormatProxy()
    /// Whether the wikilink picker popover is shown.
    @State private var showWikilinkPicker = false
    /// In-progress filename edit in the header; kept in sync with the note's filename while not editing.
    @State private var draftFilename: String = ""
    /// Whether the header's filename field is in edit mode.
    @State private var isEditingFilename = false
    /// `true` while ``NoteStore/renameNote(_:to:onComplete:)`` (including the wikilink cascade) runs.
    @State private var isRenamingInProgress = false
    /// Number of wikilinks updated by the last rename; shown for 4 s, then reset to `nil`.
    @State private var wikilinkRenameCount: Int? = nil
    /// Task that clears ``wikilinkRenameCount`` after the feedback delay; cancelled on a new rename.
    @State private var renameMessageTask: Task<Void, Never>? = nil

    var body: some View {
        MarkdownEditorView(
            text: $viewModel.body,
            onTextChanged: viewModel.scheduleAutosave,
            onWikilinkTapped: { name in
                if let target = store.notes.first(where: { $0.filename == name }) {
                    store.selectedNoteID = target.id
                }
            },
            notesDirectoryURL: FileService.notesDirectoryURL,
            formatProxy: formatProxy,
            header: FrontmatterView(
                filename: noteMetadata.filename,
                draftFilename: $draftFilename,
                isEditingFilename: $isEditingFilename,
                isRenamingInProgress: isRenamingInProgress,
                wikilinkRenameCount: wikilinkRenameCount,
                otherFilenames: store.notes.filter { $0.id != noteMetadata.id }.map(\.filename),
                tags: $viewModel.tags,
                allTags: store.allTags,
                onTagsChanged: viewModel.scheduleAutosave,
                onApplyRename: {
                    let oldName = noteMetadata.filename
                    let newName = draftFilename.trimmingCharacters(in: .whitespaces)
                    viewModel.flushAutosave()
                    renameMessageTask?.cancel()
                    renameMessageTask = nil
                    isRenamingInProgress = true
                    wikilinkRenameCount = nil
                    store.renameNote(noteMetadata, to: newName) { updatedFilenames in
                        isRenamingInProgress = false
                        wikilinkRenameCount = updatedFilenames.count
                        renameMessageTask = Task {
                            try? await Task.sleep(for: .seconds(4))
                            guard !Task.isCancelled else { return }
                            wikilinkRenameCount = nil
                            isEditingFilename = false
                        }
                    }
                }
            )
        )
        .toolbar { editorToolbar }
        .task(id: noteMetadata.id) {
            let noteID = noteMetadata.id
            guard let full = try? await store.loadFullNote(noteMetadata) else { return }
            viewModel.load(note: full)
            draftFilename = full.filename
            // Looks up the note fresh from the store by id at save time (rather than closing
            // over `noteMetadata`/`full`) so a rename that lands between now and the next
            // autosave is reflected in the fileURL/filename we save to.
            viewModel.onSave = { [weak store] body, tags in
                guard let store, let current = store.notes.first(where: { $0.id == noteID }) else { return }
                let updated = Note(
                    id: current.id,
                    filename: current.filename,
                    tags: tags,
                    body: body,
                    fileURL: current.fileURL,
                    isBookmarked: current.isBookmarked,
                    modifiedAt: current.modifiedAt,
                    createdAt: current.createdAt
                )
                store.updateNote(updated)
            }
        }
        .onChange(of: noteMetadata) { oldValue, newValue in
            // View identity is `.id(note.id)` upstream, so a different note always gets a
            // fresh NoteEditorView instance — this only ever fires for the same note changed
            // externally (e.g. iCloud sync from another device, or the MCP server writing to
            // it). Only pull in fresh content if the user has no unsaved local edits —
            // otherwise we'd clobber what they're currently typing.
            guard !viewModel.isDirty else { return }
            guard newValue.modifiedAt != oldValue.modifiedAt || newValue.filename != oldValue.filename else { return }
            Task {
                guard let full = try? await store.loadFullNote(newValue) else { return }
                viewModel.load(note: full)
            }
            if !isEditingFilename {
                draftFilename = newValue.filename
            }
        }
        .onDisappear {
            viewModel.flushAutosave()
        }
    }

    // MARK: - Toolbar

    /// Placement of the back/forward buttons: `.topBarLeading` on iOS, `.navigation` on macOS.
    private var navigationPlacement: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .navigation
        #endif
    }

    /// Editor toolbar: browser-style back/forward over ``NoteStore`` history, a "Format" control
    /// group routed through ``formatProxy`` (bold, italic, strikethrough, code, bullet/numbered list,
    /// wikilink picker), and primary actions (delete with confirmation, bookmark toggle, share body).
    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: navigationPlacement) {
            Button { store.navigateBack() } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(!store.canNavigateBack)
            .help("Back")

            Button { store.navigateForward() } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(!store.canNavigateForward)
            .help("Forward")
        }

        ToolbarItemGroup {
            ControlGroup("Format", systemImage: "textformat") {
                Button { formatProxy.applyWrap("**", "**") } label: {
                    Label("Bold", systemImage: "bold")
                }
                .help("Bold")
                Button { formatProxy.applyWrap("_", "_") } label: {
                    Label("Italic", systemImage: "italic")
                }
                .help("Italic")
                Button { formatProxy.applyWrap("~~", "~~") } label: {
                    Label("Strikethrough", systemImage: "strikethrough")
                }
                .help("Strikethrough")
                Button { formatProxy.applyCode() } label: {
                    Label("Code", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .help("Code")
                Button { formatProxy.applyPrefix("- ") } label: {
                    Label("Bullet List", systemImage: "list.bullet")
                }
                .help("Bullet list")
                Button { formatProxy.applyPrefix("1. ") } label: {
                    Label("Numbered List", systemImage: "list.number")
                }
                .help("Numbered list")
                Button { showWikilinkPicker = true } label: {
                    Label("Insert Link", systemImage: "link.badge.plus")
                }
                .help("Insert wikilink")
                .popover(isPresented: $showWikilinkPicker, arrowEdge: .bottom) {
                    WikilinkPickerView(notes: store.notes.filter { $0.id != noteMetadata.id }) { wikilink in
                        formatProxy.insertText(wikilink)
                        showWikilinkPicker = false
                    }
                }
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button("Delete Note", systemImage: "trash", role: .destructive) {
                showDeleteConfirmation = true
            }
            .help("Delete note")
            .confirmationDialog("Delete \"\(noteMetadata.filename)\"?", isPresented: $showDeleteConfirmation) {
                Button("Delete", role: .destructive) {
                    viewModel.cancelAutosave()
                    store.deleteNote(noteMetadata)
                }
            } message: {
                Text("This note will be permanently deleted.")
            }

            Button {
                store.toggleBookmark(for: noteMetadata.id)
            } label: {
                Label(
                    noteMetadata.isBookmarked ? "Remove Bookmark" : "Add Bookmark",
                    systemImage: noteMetadata.isBookmarked ? "bookmark.fill" : "bookmark"
                )
                .foregroundStyle(noteMetadata.isBookmarked ? Color.accentColor : Color.primary)
            }
            .accessibilityLabel(noteMetadata.isBookmarked ? "Remove bookmark" : "Add bookmark")
            .help(noteMetadata.isBookmarked ? "Remove bookmark" : "Add bookmark")

            ShareLink(item: viewModel.body) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .help("Share note")
        }
    }
}
