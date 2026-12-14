import CryptoKit
import Foundation
import USearch

/// On-device hybrid search index for notes: semantic vectors plus keyword full-text, and the
/// wikilink graph.
///
/// **Role.** The macOS implementation of ``NoteIndexing``, created in `mcpnotes_App.swift` and
/// owned by ``NoteStore``, which feeds it notes through its debounced per-note indexing queue
/// (see `scheduleIndexing(for:)`). On iOS ``NoOpNoteIndexer`` is used instead.
///
/// **Hybrid search.** Each note is split into up to `maxChunksPerNote` chunks (filename,
/// tags, then markdown-stripped paragraphs); each chunk is embedded with the e5 `"passage: "`
/// prefix and stored as a 384-dim cosine vector in a USearch HNSW index (`notes.usearch`).
/// ``searchRanked(query:limit:)`` embeds the query with the `"query: "` prefix and returns the
/// best chunk score per note. Independently, ``searchBM25Ranked(query:limit:)`` queries a
/// SQLite FTS5 table with BM25 ranking. The indexer does not fuse the two lists itself: the
/// app's sidebar "Related" section uses vector scores only, while the `mcpnotes-server`
/// `rag_search` tool reads this same index and fuses both with reciprocal rank fusion.
/// Embedding is delegated to an injected ``NoteEmbedding`` (default ``XPCNoteEmbedder``, which
/// runs multilingual-e5-small in the `mcpnotes-embeddings` XPC service; the model is downloaded
/// from the Hugging Face Hub on first use and cached).
///
/// **Incremental sync.** An MD5 of body + sorted tags is stored per note in ``IndexDatabase``;
/// ``indexAll(_:)`` and ``indexNoteIfChanged(_:)`` skip notes whose hash (and, for the latter,
/// filename) are unchanged, so no ML inference runs for them.
///
/// **Persistence and crash safety.** Writes are batched by a 3-second deferred
/// ``saveToDisk()``. ``removeNote(id:)`` records removed chunk keys in `pending_removes`
/// synchronously; ``loadFromDisk()`` replays them on cold start and ``saveToDisk()`` clears
/// them only after the `.usearch` file is written, so removals are idempotent across crashes.
/// ``loadFromDisk()`` runs six integrity checks and resets the index (returning `true`) if any
/// fails. An `index_dirty` meta flag brackets every save.
///
/// **Storage.** `mcpnotes/rag/` inside the `group.mcp-notes` app-group container (falling back
/// to Application Support), never synced to iCloud. The `mcpnotes-server` process reads the
/// same files for `rag_search` and `get_note_links`.
///
/// **Isolation/platform.** A Swift `actor`; **macOS-only** (platform-filtered out of the iOS
/// build). Bump `currentIndexVersion` when chunking or index format changes.
actor NoteIndexer: NoteIndexing {

    // MARK: - Constants

    /// multilingual-e5-small hidden size (vector dimension of every chunk embedding).
    private nonisolated static let dimensions: UInt32 = 384
    /// Bump when the chunking strategy or index format changes to force a full re-index.
    ///
    /// Compared against the persisted `index_version` in ``loadFromDisk()``; a mismatch wipes the
    /// database and starts fresh.
    private nonisolated static let currentIndexVersion = 8
    /// Upper bound on the number of chunk vectors produced per note (filename + tags + paragraphs).
    private nonisolated static let maxChunksPerNote = 20

    // MARK: - State

    /// Produces chunk and query embeddings; ``XPCNoteEmbedder`` unless injected (tests pass `MockNoteEmbedder`).
    private let embedder: any NoteEmbedding
    /// In-memory USearch HNSW index (cosine, 384 dims, F32), keyed by chunk key; persisted to `notes.usearch`.
    private var vectorIndex: USearchIndex = .make(metric: .cos, dimensions: 384, connectivity: 16, quantization: .F32)
    /// Maps each note UUID to the keys of all its indexed chunks.
    private var uuidToKeys: [UUID: [UInt64]] = [:]
    /// Reverse of ``uuidToKeys``: maps each chunk key back to its note, used to group search hits.
    private var keyToUUID: [UInt64: UUID] = [:]
    /// Next chunk key to assign. Monotonically increasing; persisted as `next_key` meta and used by
    /// ``loadFromDisk()`` as an upper bound when validating keys.
    private var nextKey: UInt64 = 1
    /// The pending 3-second deferred save started by ``scheduleSave()``; replaced on every mutation.
    private var saveTask: Task<Void, Never>?

    // MARK: - Paths

    /// Filesystem path of `notes.usearch`.
    private let indexPath: String
    /// SQLite side of the index (chunk mappings, hashes, FTS5, tags, filenames, links, pending removes).
    private let db: IndexDatabase

    // MARK: - Init

    /// Creates the indexer and its storage directory.
    ///
    /// Does not load persisted state; call ``loadFromDisk()`` afterwards.
    ///
    /// - Parameters:
    ///   - storageDirectory: Directory for `notes.usearch` and `notes-index.db`. Defaults to
    ///     `mcpnotes/rag/` in the `group.mcp-notes` app-group container, or Application Support if
    ///     the group container is unavailable. Tests pass a temporary directory.
    ///   - embedder: The embedding backend. Defaults to a new ``XPCNoteEmbedder``.
    init(storageDirectory: URL? = nil, embedder: (any NoteEmbedding)? = nil) {
        self.embedder = embedder ?? XPCNoteEmbedder()
        let dir: URL
        if let custom = storageDirectory {
            dir = custom
        } else {
            let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.app.ackermann.mcp-notes")
                ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            dir = base.appendingPathComponent("mcpnotes/rag", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        indexPath = dir.appendingPathComponent("notes.usearch").path
        db = IndexDatabase(url: dir.appendingPathComponent("notes-index.db"))
        vectorIndex.reserve(64)
    }

    // MARK: - NoteIndexing

    /// Returns the number of indexed notes (not chunk vectors).
    func indexedCount() async -> Int { uuidToKeys.count }

    /// Returns the IDs of every note that currently has chunk vectors in the index.
    func allIndexedIDs() async -> Set<UUID> { Set(uuidToKeys.keys) }

    // MARK: - Lifecycle

    /// Loads the persisted vector index and key mappings. Call once on app launch after
    /// ``NoteStore`` has loaded note metadata.
    ///
    /// If the stored `index_version` matches `currentIndexVersion` and `notes.usearch` exists,
    /// the index is loaded and validated by six integrity checks; any failure wipes both the
    /// vectors and the database and returns `true`:
    /// 1. `index_dirty` is set — a previous save was interrupted mid-write.
    /// 2. The `.usearch` header's vector count is ≥ `next_key` — the file is corrupt (checked
    ///    *before* loading, because USearch raises an uncatchable `NSException` on corrupt input).
    /// 3. The loaded index has zero vectors — its HNSW entry point may reference a deleted node,
    ///    which would crash on the next `add`.
    /// 4. `note_chunks` contains a key ≥ `next_key` — a previous `indexAll` was interrupted.
    /// 5. USearch has vectors but the database has no chunk mappings — a `removeNote` whose
    ///    deferred save never ran.
    /// 6. After replaying `pending_removes`, the vector count differs from the total number of
    ///    chunk keys in the database.
    ///
    /// On a version mismatch or missing `.usearch` file the database is cleared and `false` is
    /// returned (fresh start; notes are indexed normally through the queue).
    ///
    /// - Returns: `true` if the index was corrupted or inconsistent and had to be reset (the caller
    ///   should trigger a full re-index), `false` on a normal load or fresh start.
    @discardableResult
    func loadFromDisk() async -> Bool {
        // Try current SQLite format first.
        if let storedVersion = db.intMeta("index_version"),
           storedVersion == Self.currentIndexVersion,
           FileManager.default.fileExists(atPath: indexPath) {
            let storedNextKey = UInt64(db.intMeta("next_key") ?? 1)

            // If the dirty flag is set, the previous save was interrupted mid-write (e.g. by
            // an uncaught NSException from USearch). The .usearch file may be corrupt — reset.
            if db.intMeta("index_dirty") == 1 {
                vectorIndex = USearchIndex.make(
                    metric: .cos, dimensions: Self.dimensions, connectivity: 16, quantization: .F32
                )
                vectorIndex.reserve(64)
                db.clearAll()
                return true
            }

            // Validate the usearch file header BEFORE loading. USearch's load() throws an
            // NSException on corrupt input, which is uncatchable in Swift and kills the process.
            // The index_dense_t format starts with [uint32 vector_count][uint32 bytes_per_vector].
            // Tested against USearch 2.x — bump currentIndexVersion if the library is upgraded.
            // If the claimed vector count meets or exceeds storedNextKey (= max key ever assigned + 1),
            // the file is corrupt — skip the load entirely and force a clean re-index.
            if let fileData = FileManager.default.contents(atPath: indexPath),
               fileData.count >= 4 {
                let claimedCount = fileData.withUnsafeBytes { $0.load(as: UInt32.self) }
                if UInt64(claimedCount) >= storedNextKey {
                    vectorIndex = USearchIndex.make(
                        metric: .cos, dimensions: Self.dimensions, connectivity: 16, quantization: .F32
                    )
                    vectorIndex.reserve(64)
                    db.clearAll()
                    return true
                }
            }

            vectorIndex.load(path: indexPath)

            let loadedCount = vectorIndex.count

            // If the loaded index has no active vectors, the HNSW entry-point may still
            // reference a soft-deleted node (USearch does not reset it on remove()).
            // Calling add() on such an index throws an uncatchable NSException. Reset.
            if loadedCount == 0 {
                vectorIndex = USearchIndex.make(
                    metric: .cos, dimensions: Self.dimensions, connectivity: 16, quantization: .F32
                )
                vectorIndex.reserve(64)
                db.clearAll()
                return true
            }

            let capacity = max(UInt32(loadedCount) + 16, 64)
            vectorIndex.reserve(capacity)

            // Detect inconsistency: note_chunks has keys beyond what notes.usearch contains.
            // This happens when a previous session was interrupted mid-indexAll().
            // Force a clean re-index by wiping the persisted state.
            let maxChunkKey = db.maxChunkKey() ?? 0
            if maxChunkKey >= storedNextKey {
                vectorIndex = USearchIndex.make(
                    metric: .cos, dimensions: Self.dimensions, connectivity: 16, quantization: .F32
                )
                vectorIndex.reserve(64)
                db.clearAll()
                return true
            }

            nextKey = storedNextKey
            for uuid in db.allUUIDs() {
                let keys = db.chunkKeys(for: uuid)
                uuidToKeys[uuid] = keys
                for key in keys { keyToUUID[key] = uuid }
            }

            // Detect the inverse inconsistency: usearch has active vectors but the DB has
            // no chunk mappings. This happens when removeNote() cleared the DB synchronously
            // but the deferred save (scheduleSave) was cancelled by app termination before
            // it could write the updated usearch file to disk.
            if loadedCount > 0, uuidToKeys.isEmpty {
                vectorIndex = USearchIndex.make(
                    metric: .cos, dimensions: Self.dimensions, connectivity: 16, quantization: .F32
                )
                vectorIndex.reserve(64)
                db.clearAll()
                return true
            }

            // Apply removes recorded synchronously by removeNote() whose deferred usearch save
            // (scheduleSave) never completed — e.g. the app quit within the 3-second window.
            // Pending keys are NOT cleared here; saveToDisk() clears them after persisting the
            // updated usearch file, making the application idempotent across crashes.
            let pendingKeys = db.pendingRemoveKeys()
            for key in pendingKeys {
                vectorIndex.remove(key: key)
                keyToUUID.removeValue(forKey: key)
            }

            // Verify consistency after applying pending removes.
            // A remaining mismatch indicates genuine corruption — reset and force re-index.
            let totalDBKeys = uuidToKeys.values.reduce(0) { $0 + $1.count }
            if vectorIndex.count != totalDBKeys {
                vectorIndex = USearchIndex.make(
                    metric: .cos, dimensions: Self.dimensions, connectivity: 16, quantization: .F32
                )
                vectorIndex.reserve(64)
                uuidToKeys = [:]
                keyToUUID = [:]
                nextKey = 1
                db.clearAll()
                return true
            }

            return false
        }

        // Fresh start: version mismatch or missing usearch file.
        // clearAll() instead of clearHashes() prevents stale note_chunks / FTS / meta entries
        // from an older schema surviving into the new session, which would cause a false
        // count mismatch on the next cold start and trigger an unnecessary full reset.
        db.clearAll()
        return false
    }

    /// Persists the vector index and its bookkeeping to disk.
    ///
    /// Cancels any pending deferred save, sets `index_dirty` before writing `notes.usearch` and
    /// clears it afterwards, stores `index_version` and `next_key`, then clears `pending_removes`.
    /// No-op if the storage directory no longer exists (e.g. a deleted test temp directory).
    func saveToDisk() {
        saveTask?.cancel()
        saveTask = nil
        let storageDir = URL(fileURLWithPath: indexPath).deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: storageDir.path) else { return }
        // Mark dirty before writing so a crash mid-save is detected on next launch.
        db.setMeta("index_dirty", 1)
        vectorIndex.save(path: indexPath)
        db.setMeta("index_dirty", 0)
        db.setMeta("index_version", Self.currentIndexVersion)
        db.setMeta("next_key", Int(nextKey))
        db.clearPendingRemoves()
    }

    // MARK: - Indexing

    /// Unconditionally indexes or re-indexes a single note, then schedules a deferred save.
    ///
    /// The note is chunked into filename, tags and markdown-stripped paragraphs (at most
    /// `maxChunksPerNote`); each chunk is embedded with the E5 `"passage: "` prefix.
    ///
    /// - Parameter note: The note with its full body loaded.
    /// - Throws: Embedding errors from the injected ``NoteEmbedding``.
    func indexNote(_ note: Note) async throws {
        try await indexNoteCore(note)
        scheduleSave()
    }

    /// Indexes a note only if its content hash (body + sorted tags) or filename changed since the
    /// last indexing; otherwise returns immediately without ML inference.
    ///
    /// Used by ``NoteStore``'s per-note queue worker during load, edits, renames and external reloads.
    ///
    /// - Parameter note: The note with its full body loaded.
    /// - Throws: Embedding errors from the injected ``NoteEmbedding``.
    func indexNoteIfChanged(_ note: Note) async throws {
        let hashUnchanged = db.md5(for: note.id) == NoteIndexer.contentHash(for: note)
        let filenameUnchanged = db.filenameForID(note.id) == note.filename
        guard !hashUnchanged || !filenameUnchanged else { return }
        try await indexNoteCore(note)
        scheduleSave()
    }

    /// Core indexing without triggering a save — shared by ``indexNote(_:)``,
    /// ``indexNoteIfChanged(_:)`` and ``indexAll(_:)`` (which saves once at the end of the batch).
    ///
    /// Removes the note's old chunk vectors, embeds the new chunks one at a time, then writes
    /// chunk keys, MD5 hash, FTS row, tags, filename and resolved wikilink targets to ``db``.
    /// If the note is removed while an embedding is in flight (detected by ``uuidToKeys`` losing
    /// the entry after an `await`), indexing stops without writing database rows.
    ///
    /// - Throws: Embedding errors; vectors added before the error stay in the index.
    private func indexNoteCore(_ note: Note) async throws {
        // Remove all existing chunk keys for this note before re-indexing.
        if let oldKeys = uuidToKeys[note.id] {
            for key in oldKeys {
                vectorIndex.remove(key: key)
                keyToUUID.removeValue(forKey: key)
            }
        }
        uuidToKeys[note.id] = []

        let tags = note.tags.isEmpty ? "" : note.tags.joined(separator: " ")
        let cleanBody = MarkdownPatterns.stripMarkdown(note.body)

        // Metadata as separate chunks: filename, tags (non-empty only).
        let metaChunks = [note.filename, tags].filter { !$0.isEmpty }
        let chunks = Array((metaChunks + NoteIndexer.paragraphs(cleanBody)).prefix(Self.maxChunksPerNote))

        let needed = max(UInt32(vectorIndex.count) + UInt32(chunks.count), 64)
        vectorIndex.reserve(needed)

        for chunk in chunks {
            let vector = try await embed("passage: \(chunk)")
            // Re-check after await: note may have been deleted while embedding was running.
            guard uuidToKeys[note.id] != nil else { return }
            let key = nextKey
            nextKey += 1
            uuidToKeys[note.id]!.append(key)
            keyToUUID[key] = note.id
            vectorIndex.add(key: key, vector: vector)
        }

        db.setChunkKeys(uuidToKeys[note.id] ?? [], for: note.id)
        db.setMD5(NoteIndexer.contentHash(for: note), for: note.id)
        let ftsContent = ([note.filename] + note.tags + [cleanBody])
            .filter { !$0.isEmpty }.joined(separator: " ")
        db.insertFTS(uuid: note.id, content: ftsContent)
        db.upsertTags(note.tags, for: note.id)
        db.upsertMeta(filename: note.filename, for: note.id)
        let linkTargets = NoteIndexer.extractWikilinkNames(from: note.body)
            .compactMap { db.resolveFilename($0) }
        db.setLinks(source: note.id, targets: linkTargets)
    }

    /// Removes a note and all its chunk vectors, FTS row, tags, metadata and links (both
    /// directions) from the index, then schedules a deferred save.
    ///
    /// The removed chunk keys are recorded in `pending_removes` synchronously so that, if the app
    /// quits before the deferred save writes `notes.usearch`, ``loadFromDisk()`` can replay the
    /// removal. No-op if the note is not indexed.
    ///
    /// - Parameter id: The note's `uid`.
    func removeNote(id: UUID) {
        guard let keys = uuidToKeys[id] else { return }
        for key in keys {
            vectorIndex.remove(key: key)
            keyToUUID.removeValue(forKey: key)
        }
        uuidToKeys.removeValue(forKey: id)
        db.removeChunks(for: id)
        db.removeMD5(for: id)
        db.deleteFTS(uuid: id)
        db.removeTags(for: id)
        db.removeMeta(for: id)
        db.removeLinks(source: id)
        db.removeLinksTo(target: id)
        db.addPendingRemoves(keys: keys)
        scheduleSave()
    }

    /// Incrementally syncs the index to `notes`: removes notes no longer present, skips notes whose
    /// MD5 is unchanged, re-indexes new or modified ones, and saves once at the end.
    ///
    /// Notes with chunk keys but no stored hash (migrated from an older format) get their hash
    /// recorded without re-embedding. All filenames are written to `note_meta` before indexing so
    /// wikilinks resolve regardless of processing order.
    ///
    /// - Parameter notes: Every note that should be in the index, with full bodies.
    /// - Throws: Embedding errors; already-processed notes remain indexed but no save is performed.
    func indexAll(_ notes: [Note]) async throws {
        // Remove notes that no longer exist on disk.
        let incomingIDs = Set(notes.map(\.id))
        let staleIDs = uuidToKeys.keys.filter { !incomingIDs.contains($0) }
        for id in staleIDs { removeNote(id: id) }

        // Filter to notes that need (re)indexing.
        let toIndex = notes.filter { note in
            let hash = NoteIndexer.contentHash(for: note)
            // Migrated note: chunk keys exist in memory but MD5 not yet stored.
            // Record the hash and skip re-indexing to preserve the HNSW graph.
            if db.md5(for: note.id) == nil, uuidToKeys[note.id] != nil {
                db.setMD5(hash, for: note.id)
                return false
            }
            return db.md5(for: note.id) != hash
        }
        guard !toIndex.isEmpty else {
            saveToDisk()
            return
        }

        let needed = max(UInt32(vectorIndex.count) + UInt32(toIndex.count * Self.maxChunksPerNote), 64)
        vectorIndex.reserve(needed)

        // Pre-populate note_meta for all notes being indexed so that cross-note
        // wikilink resolution succeeds regardless of processing order.
        for note in toIndex { db.upsertMeta(filename: note.filename, for: note.id) }

        for note in toIndex {
            try await indexNoteCore(note)
        }
        saveToDisk()
    }

    /// Clears stored MD5 hashes so the next ``indexAll(_:)`` re-indexes all notes.
    func clearHashStore() {
        db.clearHashes()
    }

    /// Wipes the entire index (in-memory vectors, key maps and every database table). Used by
    /// ``NoteStore/reindexAll()`` before a manual full re-index from Settings.
    ///
    /// Does not save; the empty `.usearch` file is written by the next save.
    func resetAndClearIndex() {
        uuidToKeys = [:]
        keyToUUID = [:]
        nextKey = 1
        vectorIndex = USearchIndex.make(metric: .cos, dimensions: Self.dimensions, connectivity: 16, quantization: .F32)
        db.clearAll()
    }

    // MARK: - Search

    /// Returns notes ranked by FTS5 BM25 keyword relevance (rank 1 = best match).
    ///
    /// - Parameters:
    ///   - query: Free-text query; FTS5 operator characters are stripped.
    ///   - limit: Maximum number of notes.
    /// - Returns: `(id, rank)` pairs ordered by relevance.
    func searchBM25Ranked(query: String, limit: Int = 10) -> [(id: UUID, rank: Int)] {
        db.searchFTS(query: query, limit: limit)
            .enumerated().map { (id: $0.element.0, rank: $0.offset + 1) }
    }

    /// Returns note UUIDs ranked by semantic similarity, closest first.
    ///
    /// - Throws: Embedding errors.
    func search(query: String, limit: Int = 10) async throws -> [UUID] {
        try await searchRanked(query: query, limit: limit).map(\.id)
    }

    /// Returns note UUIDs with their best-chunk cosine similarity scores (0–1), highest first.
    ///
    /// Embeds the query with the E5 `"query: "` prefix, fetches `limit * 5` nearest chunk vectors
    /// so enough distinct notes survive grouping, and keeps the best chunk score per note.
    ///
    /// - Parameters:
    ///   - query: Free-text query.
    ///   - limit: Maximum number of notes.
    /// - Returns: Empty if the index has no vectors.
    /// - Throws: Embedding errors.
    func searchRanked(query: String, limit: Int = 10) async throws -> [(id: UUID, score: Float)] {
        guard vectorIndex.count > 0 else { return [] }
        let queryVector = try await embed("query: \(query)")

        // Fetch extra chunk vectors to guarantee enough distinct notes after grouping.
        let (keys, distances) = vectorIndex.search(vector: queryVector, count: limit * 5)

        // Group by note UUID — keep best (highest) chunk score per note.
        var rawScores: [UUID: Float] = [:]
        for (key, distance) in zip(keys, distances) {
            guard let uuid = keyToUUID[key] else { continue }
            let score = 1 - distance
            if (rawScores[uuid] ?? 0) < score {
                rawScores[uuid] = score
            }
        }

        // Trim to top `limit` notes.
        var scores: [UUID: Float] = [:]
        for (uuid, score) in rawScores.sorted(by: { $0.value > $1.value }).prefix(limit) {
            scores[uuid] = score
        }

        return scores.sorted { $0.value > $1.value }.map { (id: $0.key, score: $0.value) }
    }

    // MARK: - Private: embedding

    /// Forwards to the injected ``embedder``.
    private func embed(_ text: String) async throws -> [Float] {
        try await embedder.embed(text)
    }

    // MARK: - Link graph

    /// Returns the IDs of notes that `noteID` links to via resolved `[[wikilinks]]`.
    func outgoingLinks(from noteID: UUID) async -> [UUID] { db.outgoingLinks(from: noteID) }
    /// Returns the IDs of notes linking to `noteID` (backlinks).
    func incomingLinks(to noteID: UUID) async -> [UUID] { db.incomingLinks(to: noteID) }
    /// Returns every resolved wikilink edge, used by the wikilink graph window.
    func allLinks() async -> [(source: UUID, target: UUID)] { db.allLinks() }

    // MARK: - Private: chunking

    /// Split markdown-stripped body into non-empty paragraphs.
    private nonisolated static func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Extracts the trimmed target names of all `[[name]]` wikilinks in a raw markdown body.
    ///
    /// Names are later resolved case-insensitively against indexed filenames; unresolved names
    /// (e.g. notes not yet indexed) produce no edge.
    private nonisolated static func extractWikilinkNames(from body: String) -> [String] {
        body.matches(of: /\[\[([^\]]+)\]\]/)
            .map { String($0.output.1).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Private: deferred save

    /// Debounces persistence: cancels any pending save and starts a new one after 3 seconds.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await self.performDeferredSave()
        }
    }

    /// Runs ``saveToDisk()`` from the deferred save task.
    private func performDeferredSave() async {
        saveToDisk()
    }

    // MARK: - Private: content hash

    /// Hex MD5 of body + sorted, concatenated tags, used purely for change detection (not
    /// cryptography). Filename is intentionally excluded; renames are detected separately.
    private nonisolated static func contentHash(for note: Note) -> String {
        let raw = note.body + note.tags.sorted().joined()
        let digest = Insecure.MD5.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
