import Foundation

/// The search/index backend interface that ``NoteStore`` depends on.
///
/// Abstracts the RAG index so ``NoteStore`` is platform-agnostic and testable. Conformances:
/// - ``NoteIndexer`` — the real macOS implementation (USearch vectors + SQLite FTS5 BM25,
///   MD5-based incremental sync, wikilink graph).
/// - ``NoOpNoteIndexer`` — used on iOS, where every call is a no-op returning empty results.
/// - `MockNoteIndexer` — in the test target (`NoteStoreTests.swift`), records calls.
///
/// This protocol is not platform-filtered and compiles on both macOS and iOS. All requirements
/// are `async` so actor conformances can satisfy them.
protocol NoteIndexing {
    /// Load persisted index. Returns `true` if the index was corrupted or inconsistent
    /// and had to be reset (triggering a full re-index), `false` on a normal load or fresh start.
    func loadFromDisk() async -> Bool
    /// The number of indexed notes (not chunk vectors).
    func indexedCount() async -> Int
    /// Incrementally syncs the index to `notes`: removes notes no longer present, skips notes
    /// whose content hash is unchanged, and (re)indexes the rest.
    ///
    /// - Parameter notes: The complete set of notes that should be in the index, with full bodies.
    /// - Throws: Embedding errors.
    func indexAll(_ notes: [Note]) async throws
    /// Unconditionally (re)indexes a single note.
    ///
    /// - Parameter note: The note with its full body loaded.
    /// - Throws: Embedding errors.
    func indexNote(_ note: Note) async throws
    /// (Re)indexes a note only if its body/tags hash or filename changed since it was last
    /// indexed; otherwise returns without running ML inference. Used by ``NoteStore``'s
    /// per-note indexing queue worker.
    ///
    /// - Parameter note: The note with its full body loaded.
    /// - Throws: Embedding errors.
    func indexNoteIfChanged(_ note: Note) async throws
    /// The IDs of every note currently present in the index.
    func allIndexedIDs() async -> Set<UUID>
    /// Removes a note's vectors, FTS row, tags, metadata and links from the index.
    ///
    /// - Parameter id: The note's `uid`.
    func removeNote(id: UUID) async
    /// Clears stored content hashes so the next ``indexAll(_:)`` re-embeds every note.
    func clearHashStore() async
    /// Wipes the whole index (vectors and database). Used before a manual full re-index.
    func resetAndClearIndex() async
    /// Semantic search returning note IDs, closest first.
    ///
    /// - Parameters:
    ///   - query: Free-text query.
    ///   - limit: Maximum number of notes to return.
    /// - Throws: Embedding errors.
    func search(query: String, limit: Int) async throws -> [UUID]
    /// Semantic search returning note IDs with their best-chunk cosine similarity (0–1),
    /// highest first.
    ///
    /// - Parameters:
    ///   - query: Free-text query.
    ///   - limit: Maximum number of notes to return.
    /// - Throws: Embedding errors.
    func searchRanked(query: String, limit: Int) async throws -> [(id: UUID, score: Float)]
    /// Keyword search via SQLite FTS5 BM25, returning note IDs with a 1-based rank (1 = best).
    ///
    /// - Parameters:
    ///   - query: Free-text query (FTS5 operator characters are stripped; terms are ANDed).
    ///   - limit: Maximum number of notes to return.
    func searchBM25Ranked(query: String, limit: Int) async -> [(id: UUID, rank: Int)]
    /// IDs of notes that `noteID` links to via `[[wikilink]]`.
    func outgoingLinks(from noteID: UUID) async -> [UUID]
    /// IDs of notes that link to `noteID` via `[[wikilink]]` (backlinks).
    func incomingLinks(to noteID: UUID) async -> [UUID]
    /// Every resolved wikilink edge in the vault, used by the wikilink graph window.
    func allLinks() async -> [(source: UUID, target: UUID)]
}
