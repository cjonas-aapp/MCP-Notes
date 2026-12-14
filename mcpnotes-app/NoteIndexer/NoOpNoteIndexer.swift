import Foundation

/// No-op ``NoteIndexing`` conformance used on platforms (iOS) where the RAG/FTS index,
/// its SQLite/USearch storage, and the embeddings XPC service are not available.
///
/// This file is not platform-filtered and compiles on both macOS and iOS. It is selected with
/// `#if os(macOS)` in `mcpnotes_App.swift` (and the `ContentView` preview) in place of the real
/// ``NoteIndexer`` and handed to ``NoteStore``. Every method returns an empty/neutral result
/// immediately, so iOS search falls back to title/content matching only and no semantic
/// "Related" results or wikilink graph data ever appear.
actor NoOpNoteIndexer: NoteIndexing {
    /// Always `false` — there is no persisted index that could be corrupted.
    func loadFromDisk() async -> Bool { false }
    /// Always `0`.
    func indexedCount() async -> Int { 0 }
    /// Does nothing.
    func indexAll(_ notes: [Note]) async throws {}
    /// Does nothing.
    func indexNote(_ note: Note) async throws {}
    /// Does nothing.
    func indexNoteIfChanged(_ note: Note) async throws {}
    /// Always empty.
    func allIndexedIDs() async -> Set<UUID> { [] }
    /// Does nothing.
    func removeNote(id: UUID) async {}
    /// Does nothing.
    func clearHashStore() async {}
    /// Does nothing.
    func resetAndClearIndex() async {}
    /// Always empty.
    func search(query: String, limit: Int) async throws -> [UUID] { [] }
    /// Always empty.
    func searchRanked(query: String, limit: Int) async throws -> [(id: UUID, score: Float)] { [] }
    /// Always empty.
    func searchBM25Ranked(query: String, limit: Int) async -> [(id: UUID, rank: Int)] { [] }
    /// Always empty.
    func outgoingLinks(from noteID: UUID) async -> [UUID] { [] }
    /// Always empty.
    func incomingLinks(to noteID: UUID) async -> [UUID] { [] }
    /// Always empty.
    func allLinks() async -> [(source: UUID, target: UUID)] { [] }
}
