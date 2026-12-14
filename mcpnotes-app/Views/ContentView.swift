import SwiftUI

/// Root view of the main window: a two-column `NavigationSplitView` with the sidebar and the
/// editor for the selected note.
///
/// View layer; shared by macOS and iOS. Reads ``NoteStore`` from the environment (injected by
/// ``MCPNotesApp``) and kicks off the cold-start ``NoteStore/load()`` in `.task`. Selection is
/// driven by ``NoteStore/selectedNoteID`` (set by `SidebarView`); the detail column shows
/// `NoteEditorView` with `.id(note.id)`, so switching notes tears down the editor and its
/// ``EditorViewModel`` — which is what releases the previous note's body (lazy loading).
///
/// Also shows a one-time alert when ``NoteStore/indexWasRecovered`` becomes `true` (the macOS
/// search index was corrupt and is being rebuilt).
struct ContentView: View {
    /// The app-wide note store.
    @Environment(NoteStore.self) private var store
    /// Drives the "Search Index Rebuilt" alert.
    @State private var showRecoveryAlert = false
#if os(macOS)
    /// Split-view column visibility, tracked so `SidebarView` can hide its toolbar items when
    /// the sidebar is collapsed.
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
#endif

    var body: some View {
        splitView
        .task {
            await store.load()
        }
        .onChange(of: store.indexWasRecovered) { _, recovered in
            if recovered { showRecoveryAlert = true }
        }
        .alert("Search Index Rebuilt", isPresented: $showRecoveryAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The search index was corrupted and has been reset. Your notes are being re-indexed now.")
        }
    }

    /// The platform-specific `NavigationSplitView` (macOS adds column-visibility tracking and a
    /// 350–370 pt sidebar width).
    @ViewBuilder
    private var splitView: some View {
#if os(macOS)
        // Track the column visibility so the sidebar can hide its toolbar items when collapsed:
        // macOS has one window-wide toolbar, so they'd otherwise migrate over the detail column.
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(isSidebarVisible: columnVisibility != .detailOnly)
                .navigationSplitViewColumnWidth(min: 350, ideal: 370)
        } detail: {
            detailContent
        }
#else
        NavigationSplitView {
            SidebarView()
        } detail: {
            detailContent
        }
#endif
    }

    /// Editor for ``NoteStore/selectedNote`` (identity-keyed by note ID), or a placeholder when
    /// nothing is selected.
    @ViewBuilder
    private var detailContent: some View {
        if let note = store.selectedNote {
            NoteEditorView(noteMetadata: note)
                .id(note.id)
        } else {
            ContentUnavailableView(
                "No Note Selected",
                systemImage: "note.text",
                description: Text("Select a note from the sidebar or create a new one.")
            )
        }
    }
}

#Preview {
#if os(macOS)
    ContentView()
        .environment(NoteStore(indexer: NoteIndexer()))
#else
    ContentView()
        .environment(NoteStore(indexer: NoOpNoteIndexer()))
#endif
}
