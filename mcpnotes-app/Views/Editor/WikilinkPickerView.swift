import SwiftUI

/// Searchable note list for inserting a `[[wikilink]]` into the editor.
///
/// Presented as a popover from the "Insert Link" button in ``NoteEditorView``'s toolbar; the
/// selected wikilink is inserted at the cursor via ``TextFormatProxy/insertText(_:)``. The search
/// field is focused on appear. Shared by macOS and iOS; fixed 260×320 pt size.
struct WikilinkPickerView: View {
    /// Candidate notes (the caller excludes the note being edited).
    let notes: [NoteMetadata]
    /// Called with the complete wikilink text, e.g. `[[My Note]]`, when a note is chosen.
    let onSelect: (String) -> Void

    /// Current filter text.
    @State private var search = ""
    /// Focus state of the search field; set to `true` on appear.
    @FocusState private var isSearchFocused: Bool

    /// Notes sorted newest-created first, filtered by a case-insensitive filename substring match
    /// when ``search`` is non-empty.
    private var filtered: [NoteMetadata] {
        let sorted = notes.sorted { $0.createdAt > $1.createdAt }
        if search.isEmpty { return sorted }
        let q = search.lowercased()
        return sorted.filter { $0.filename.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search notes…", text: $search)
                .textFieldStyle(.plain)
                .padding(10)
                .focused($isSearchFocused)

            Divider()

            if filtered.isEmpty {
                Text("No notes found")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filtered) { note in
                    Button {
                        onSelect("[[\(note.filename)]]")
                    } label: {
                        Text(note.filename)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                }
                .listStyle(.plain)
            }
        }
        .frame(width: 260, height: 320)
        .onAppear { isSearchFocused = true }
    }
}
