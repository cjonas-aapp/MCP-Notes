import SwiftUI

/// The "RAG" tab of ``SettingsView``: enables semantic search and shows the indexer's state.
///
/// Toggles the `ragEnabled` user default (read by ``SidebarView`` to gate the semantic "Related"
/// search section) and displays ``NoteStore/indexingState`` as a status row. A "Re-index All
/// Notes" button calls ``NoteStore/reindexAll()``, which clears the index and immediately
/// enqueues every note (bypassing the usual per-note indexing debounce); it is disabled while
/// indexing is in progress. A warning is shown when ``NoteStore/indexWasRecovered`` reports that
/// the on-disk index failed its integrity checks and was rebuilt.
///
/// **macOS-only** (RAG and the embeddings XPC service do not exist on iOS).
struct RAGSettingsView: View {
    /// Source of indexing state and the re-index action.
    @Environment(NoteStore.self) private var store
    /// Persisted RAG on/off switch, shared via `UserDefaults` with ``SidebarView``.
    @AppStorage("ragEnabled") private var ragEnabled = false

    var body: some View {
        Form {
            Section {
                Toggle("Enable RAG", isOn: $ragEnabled)
                Text("Semantic search indexes your notes locally and exposes them via MCP.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Indexer Status") {
                indexerStatusRow
                if store.indexWasRecovered {
                    Label("Search index was corrupted and has been rebuilt from scratch.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                }
                Button("Re-index All Notes") {
                    Task { await store.reindexAll() }
                }
                .disabled(store.indexingState.isIndexing)
            }
        }
        .formStyle(.grouped)
    }

    /// One status row per ``NoteStore/indexingState`` case: not started, progress
    /// (`indexed / total` with a spinner), ready (indexed note count) or failed.
    @ViewBuilder
    private var indexerStatusRow: some View {
        switch store.indexingState {
        case .idle:
            Label("Not started", systemImage: "clock")
                .foregroundStyle(.secondary)
        case .indexing(let indexed, let total):
            HStack(spacing: 8) {
                ProgressView()
                    .scaleEffect(0.75)
                Text("Indexing notes… \(indexed) / \(total)")
                    .foregroundStyle(.secondary)
            }
        case .ready(let count):
            Label(String(localized: "\(count) notes indexed"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Label("Indexing failed", systemImage: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }
}
