import Foundation
import SQLite3

/// SQLite-backed persistence for everything in the RAG index except the vectors themselves.
///
/// Owned exclusively by ``NoteIndexer`` (one instance, created in its initializer) and stored
/// as `notes-index.db` next to `notes.usearch` in the indexer's storage directory (the
/// `group.mcp-notes` app-group container, falling back to Application Support, under
/// `mcpnotes/rag/`). The index is never synced to iCloud. It replaced the former
/// `notes-keys.json` mapping file.
///
/// Tables:
/// - `meta` — integer key/value pairs: `index_version`, `next_key`, `index_dirty`,
///   `links_schema_version`.
/// - `note_chunks` — note UUID → USearch chunk keys (one row per chunk vector).
/// - `file_hashes` — note UUID → MD5 of body + sorted tags, for incremental sync.
/// - `notes_fts` — FTS5 table (`unicode61 remove_diacritics 2`) over filename + tags +
///   markdown-stripped body, queried with BM25.
/// - `note_tags` — note UUID → tag.
/// - `note_meta` — note UUID → filename, used to resolve `[[wikilink]]` targets.
/// - `note_links` — resolved wikilink edges (`source_uid` → `target_uid`).
/// - `pending_removes` — chunk keys removed from the in-memory USearch index whose deferred
///   `.usearch` save has not yet completed; replayed by ``NoteIndexer/loadFromDisk()`` and
///   cleared by ``NoteIndexer/saveToDisk()`` so removals are idempotent across crashes.
///
/// **macOS-only** (platform-filtered out of the iOS build). The connection is opened with
/// `SQLITE_OPEN_FULLMUTEX` and all methods are `nonisolated`, hence `@unchecked Sendable`;
/// in practice it is only called from the ``NoteIndexer`` actor. SQLite errors are swallowed —
/// reads return `nil`/empty and writes are best-effort. The `mcpnotes-server` process opens the
/// same database file read-only for `rag_search` and `get_note_links`.
final class IndexDatabase: @unchecked Sendable {
    /// The raw SQLite connection handle; closed in `deinit`.
    nonisolated(unsafe) private var db: OpaquePointer?
    /// `SQLITE_TRANSIENT`, so SQLite copies bound Swift strings before the call returns.
    private nonisolated let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Opens (or creates) the database at `url` and creates all tables if missing.
    ///
    /// Also performs a one-time migration: if `links_schema_version` is below 1, all content
    /// hashes are cleared so the next sync re-indexes every note and populates `note_links`.
    ///
    /// - Parameter url: File URL of the SQLite database.
    init(url: URL) {
        sqlite3_open_v2(url.path, &db,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        sqlite3_exec(db, """
            CREATE TABLE IF NOT EXISTS meta (
                key   TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS note_chunks (
                uuid      TEXT    NOT NULL,
                chunk_key INTEGER NOT NULL,
                PRIMARY KEY (uuid, chunk_key)
            );
            CREATE TABLE IF NOT EXISTS file_hashes (
                uuid TEXT PRIMARY KEY,
                md5  TEXT NOT NULL
            );
            CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(
                uuid UNINDEXED,
                content,
                tokenize='unicode61 remove_diacritics 2'
            );
            CREATE TABLE IF NOT EXISTS note_tags (
                uuid TEXT NOT NULL,
                tag  TEXT NOT NULL,
                PRIMARY KEY (uuid, tag)
            );
            CREATE TABLE IF NOT EXISTS note_meta (
                uuid     TEXT PRIMARY KEY,
                filename TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS note_links (
                source_uid TEXT NOT NULL,
                target_uid TEXT NOT NULL,
                PRIMARY KEY (source_uid, target_uid)
            );
            CREATE TABLE IF NOT EXISTS pending_removes (
                chunk_key INTEGER PRIMARY KEY
            );
            """, nil, nil, nil)
        let linksVersion = intMeta("links_schema_version") ?? 0
        if linksVersion < 1 {
            clearHashes()
            setMeta("links_schema_version", 1)
        }
    }

    deinit { sqlite3_close(db) }

    // MARK: meta

    /// Reads an integer value from the `meta` table.
    ///
    /// - Parameter key: The meta key (e.g. `"index_version"`, `"next_key"`, `"index_dirty"`).
    /// - Returns: The stored value, or `nil` if absent.
    nonisolated func intMeta(_ key: String) -> Int? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key = ?", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    /// Inserts or replaces an integer value in the `meta` table.
    nonisolated func setMeta(_ key: String, _ value: Int) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, transient)
        sqlite3_bind_int64(stmt, 2, Int64(value))
        sqlite3_step(stmt)
    }

    // MARK: note_chunks

    /// Returns all USearch chunk keys stored for a note.
    nonisolated func chunkKeys(for uuid: UUID) -> [UInt64] {
        var stmt: OpaquePointer?
        let uuidStr = uuid.uuidString
        guard sqlite3_prepare_v2(db, "SELECT chunk_key FROM note_chunks WHERE uuid = ?", -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, uuidStr, -1, transient)
        var keys: [UInt64] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            keys.append(UInt64(bitPattern: sqlite3_column_int64(stmt, 0)))
        }
        return keys
    }

    /// Returns every note UUID that has at least one chunk row.
    nonisolated func allUUIDs() -> Set<UUID> {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT DISTINCT uuid FROM note_chunks", -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var uuids: Set<UUID> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0),
               let uuid = UUID(uuidString: String(cString: cStr)) {
                uuids.insert(uuid)
            }
        }
        return uuids
    }

    /// Replaces a note's chunk keys in a single transaction.
    nonisolated func setChunkKeys(_ keys: [UInt64], for uuid: UUID) {
        let uuidStr = uuid.uuidString
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM note_chunks WHERE uuid = ?", -1, &delStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(delStmt, 1, uuidStr, -1, transient)
            sqlite3_step(delStmt)
            sqlite3_finalize(delStmt)
        }
        var insStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "INSERT INTO note_chunks (uuid, chunk_key) VALUES (?, ?)", -1, &insStmt, nil) == SQLITE_OK {
            for key in keys {
                sqlite3_bind_text(insStmt, 1, uuidStr, -1, transient)
                sqlite3_bind_int64(insStmt, 2, Int64(bitPattern: key))
                sqlite3_step(insStmt)
                sqlite3_reset(insStmt)
            }
            sqlite3_finalize(insStmt)
        }
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
    }

    /// Deletes all chunk rows for a note.
    nonisolated func removeChunks(for uuid: UUID) {
        var stmt: OpaquePointer?
        let uuidStr = uuid.uuidString
        guard sqlite3_prepare_v2(db, "DELETE FROM note_chunks WHERE uuid = ?", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, uuidStr, -1, transient)
        sqlite3_step(stmt)
    }

    // MARK: file_hashes

    /// Returns the stored content hash (MD5 of body + sorted tags) for a note, or `nil`.
    nonisolated func md5(for uuid: UUID) -> String? {
        var stmt: OpaquePointer?
        let uuidStr = uuid.uuidString
        guard sqlite3_prepare_v2(db, "SELECT md5 FROM file_hashes WHERE uuid = ?", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, uuidStr, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        guard let cStr = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: cStr)
    }

    /// Stores the content hash for a note.
    nonisolated func setMD5(_ md5: String, for uuid: UUID) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO file_hashes (uuid, md5) VALUES (?, ?)", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, uuid.uuidString, -1, transient)
        sqlite3_bind_text(stmt, 2, md5, -1, transient)
        sqlite3_step(stmt)
    }

    /// Deletes the content hash for a note.
    nonisolated func removeMD5(for uuid: UUID) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM file_hashes WHERE uuid = ?", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, uuid.uuidString, -1, transient)
        sqlite3_step(stmt)
    }

    /// Deletes all content hashes so the next ``NoteIndexer/indexAll(_:)`` re-embeds every note.
    nonisolated func clearHashes() {
        sqlite3_exec(db, "DELETE FROM file_hashes", nil, nil, nil)
    }

    /// Returns the largest chunk key in `note_chunks`, or `nil` if there are none.
    ///
    /// Used by ``NoteIndexer/loadFromDisk()`` to detect keys beyond the persisted `next_key`.
    nonisolated func maxChunkKey() -> UInt64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT MAX(chunk_key) FROM note_chunks", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let raw = sqlite3_column_int64(stmt, 0)
        return raw == 0 ? nil : UInt64(bitPattern: raw)
    }

    // MARK: notes_fts

    /// Replaces a note's full-text row in a single transaction.
    ///
    /// - Parameters:
    ///   - uuid: The note's `uid`.
    ///   - content: Filename, tags and markdown-stripped body joined by spaces.
    nonisolated func insertFTS(uuid: UUID, content: String) {
        let uuidStr = uuid.uuidString
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM notes_fts WHERE uuid = ?", -1, &delStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(delStmt, 1, uuidStr, -1, transient)
            sqlite3_step(delStmt)
            sqlite3_finalize(delStmt)
        }
        var insStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "INSERT INTO notes_fts(uuid, content) VALUES (?, ?)", -1, &insStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(insStmt, 1, uuidStr, -1, transient)
            sqlite3_bind_text(insStmt, 2, content, -1, transient)
            sqlite3_step(insStmt)
            sqlite3_finalize(insStmt)
        }
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
    }

    /// Deletes a note's full-text row.
    nonisolated func deleteFTS(uuid: UUID) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM notes_fts WHERE uuid = ?", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, uuid.uuidString, -1, transient)
        sqlite3_step(stmt)
    }

    /// Deletes every full-text row.
    nonisolated func clearFTS() {
        sqlite3_exec(db, "DELETE FROM notes_fts", nil, nil, nil)
    }

    // MARK: note_tags

    /// Replaces a note's tags in a single transaction.
    nonisolated func upsertTags(_ tags: [String], for uuid: UUID) {
        let uuidStr = uuid.uuidString
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM note_tags WHERE uuid = ?", -1, &delStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(delStmt, 1, uuidStr, -1, transient)
            sqlite3_step(delStmt)
            sqlite3_finalize(delStmt)
        }
        var insStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "INSERT INTO note_tags (uuid, tag) VALUES (?, ?)", -1, &insStmt, nil) == SQLITE_OK {
            for tag in tags {
                sqlite3_bind_text(insStmt, 1, uuidStr, -1, transient)
                sqlite3_bind_text(insStmt, 2, tag, -1, transient)
                sqlite3_step(insStmt)
                sqlite3_reset(insStmt)
            }
            sqlite3_finalize(insStmt)
        }
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
    }

    /// Deletes all tag rows for a note.
    nonisolated func removeTags(for uuid: UUID) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM note_tags WHERE uuid = ?", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, uuid.uuidString, -1, transient)
        sqlite3_step(stmt)
    }

    // MARK: note_meta

    /// Inserts or replaces a note's filename in `note_meta` (used for wikilink resolution).
    nonisolated func upsertMeta(filename: String, for uuid: UUID) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO note_meta (uuid, filename) VALUES (?, ?)", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, uuid.uuidString, -1, transient)
        sqlite3_bind_text(stmt, 2, filename, -1, transient)
        sqlite3_step(stmt)
    }

    /// Deletes a note's `note_meta` row.
    nonisolated func removeMeta(for uuid: UUID) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM note_meta WHERE uuid = ?", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, uuid.uuidString, -1, transient)
        sqlite3_step(stmt)
    }

    /// Returns the filename last indexed for a note, or `nil` if unknown.
    ///
    /// ``NoteIndexer/indexNoteIfChanged(_:)`` compares it against the current filename so a
    /// rename triggers a re-index even when the content hash is unchanged.
    nonisolated func filenameForID(_ id: UUID) -> String? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT filename FROM note_meta WHERE uuid = ?",
                                  -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id.uuidString, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let cStr = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: cStr)
    }

    /// Runs an FTS5 `MATCH` query ordered by BM25.
    ///
    /// - Parameters:
    ///   - query: Raw user query; sanitized via `sanitizeFTSQuery(_:)` first.
    ///   - limit: Maximum number of rows.
    /// - Returns: `(uuid, bm25)` pairs, best match first (SQLite's `bm25()` is lower-is-better).
    ///   Empty if the sanitized query is empty or the query fails.
    nonisolated func searchFTS(query: String, limit: Int) -> [(UUID, Double)] {
        let sanitized = sanitizeFTSQuery(query)
        guard !sanitized.isEmpty else { return [] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT uuid, bm25(notes_fts) FROM notes_fts WHERE notes_fts MATCH ? ORDER BY bm25(notes_fts) LIMIT ?",
            -1, &stmt, nil
        ) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, sanitized, -1, transient)
        sqlite3_bind_int64(stmt, 2, Int64(limit))
        var results: [(UUID, Double)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let cStr = sqlite3_column_text(stmt, 0),
                  let uuid = UUID(uuidString: String(cString: cStr)) else { continue }
            results.append((uuid, sqlite3_column_double(stmt, 1)))
        }
        return results
    }

    /// Strips FTS5 operator characters (`" * ( ) - ^ : \`) and collapses whitespace so arbitrary
    /// user input cannot produce an FTS5 syntax error. Remaining terms are implicitly ANDed.
    private nonisolated func sanitizeFTSQuery(_ raw: String) -> String {
        let stripped = raw.unicodeScalars.filter { !"\"*()-^:\\".contains(Character($0)) }
        return String(String.UnicodeScalarView(stripped))
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Deletes every row from every table, including `meta` and `pending_removes`.
    nonisolated func clearAll() {
        sqlite3_exec(db,
            "DELETE FROM note_chunks; DELETE FROM file_hashes; DELETE FROM meta; DELETE FROM notes_fts; DELETE FROM note_tags; DELETE FROM note_meta; DELETE FROM note_links; DELETE FROM pending_removes",
            nil, nil, nil)
    }

    // MARK: pending_removes

    /// Records chunk keys removed in memory whose `.usearch` file has not yet been re-saved.
    ///
    /// Written synchronously by ``NoteIndexer/removeNote(id:)`` so a crash before the deferred
    /// save cannot resurrect deleted vectors on the next launch.
    nonisolated func addPendingRemoves(keys: [UInt64]) {
        guard !keys.isEmpty else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR IGNORE INTO pending_removes (chunk_key) VALUES (?)", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        for key in keys {
            sqlite3_bind_int64(stmt, 1, Int64(bitPattern: key))
            sqlite3_step(stmt)
            sqlite3_reset(stmt)
        }
    }

    /// Returns all chunk keys awaiting a persisted removal.
    nonisolated func pendingRemoveKeys() -> [UInt64] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT chunk_key FROM pending_removes", -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var keys: [UInt64] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            keys.append(UInt64(bitPattern: sqlite3_column_int64(stmt, 0)))
        }
        return keys
    }

    /// Clears `pending_removes`; called only after the `.usearch` file was successfully saved.
    nonisolated func clearPendingRemoves() {
        sqlite3_exec(db, "DELETE FROM pending_removes", nil, nil, nil)
    }

    // MARK: note_links

    /// Resolves a wikilink target name to a note UUID via a case-insensitive filename match.
    ///
    /// - Returns: The matching note's UUID, or `nil` if no indexed note has that filename.
    nonisolated func resolveFilename(_ name: String) -> UUID? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT uuid FROM note_meta WHERE LOWER(filename) = LOWER(?)",
                                  -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, name, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let cStr = sqlite3_column_text(stmt, 0) else { return nil }
        return UUID(uuidString: String(cString: cStr))
    }

    /// Replaces a note's outgoing wikilink edges in a single transaction.
    nonisolated func setLinks(source: UUID, targets: [UUID]) {
        let src = source.uuidString
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM note_links WHERE source_uid = ?",
                               -1, &delStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(delStmt, 1, src, -1, transient)
            sqlite3_step(delStmt)
            sqlite3_finalize(delStmt)
        }
        var insStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "INSERT OR IGNORE INTO note_links (source_uid, target_uid) VALUES (?, ?)",
                               -1, &insStmt, nil) == SQLITE_OK {
            for target in targets {
                sqlite3_bind_text(insStmt, 1, src, -1, transient)
                sqlite3_bind_text(insStmt, 2, target.uuidString, -1, transient)
                sqlite3_step(insStmt)
                sqlite3_reset(insStmt)
            }
            sqlite3_finalize(insStmt)
        }
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
    }

    /// Returns the UUIDs of notes that `source` links to.
    nonisolated func outgoingLinks(from source: UUID) -> [UUID] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT target_uid FROM note_links WHERE source_uid = ?",
                                  -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, source.uuidString, -1, transient)
        var result: [UUID] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0),
               let uuid = UUID(uuidString: String(cString: cStr)) {
                result.append(uuid)
            }
        }
        return result
    }

    /// Returns the UUIDs of notes that link to `target`.
    nonisolated func incomingLinks(to target: UUID) -> [UUID] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT source_uid FROM note_links WHERE target_uid = ?",
                                  -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, target.uuidString, -1, transient)
        var result: [UUID] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0),
               let uuid = UUID(uuidString: String(cString: cStr)) {
                result.append(uuid)
            }
        }
        return result
    }

    /// Deletes all outgoing edges of a note.
    nonisolated func removeLinks(source: UUID) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM note_links WHERE source_uid = ?",
                                  -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, source.uuidString, -1, transient)
        sqlite3_step(stmt)
    }

    /// Returns every wikilink edge in the database.
    nonisolated func allLinks() -> [(source: UUID, target: UUID)] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT source_uid, target_uid FROM note_links",
                                  -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var result: [(source: UUID, target: UUID)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let s = sqlite3_column_text(stmt, 0), let t = sqlite3_column_text(stmt, 1),
               let src = UUID(uuidString: String(cString: s)),
               let tgt = UUID(uuidString: String(cString: t)) {
                result.append((source: src, target: tgt))
            }
        }
        return result
    }

    /// Deletes all incoming edges pointing to a note.
    nonisolated func removeLinksTo(target: UUID) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM note_links WHERE target_uid = ?",
                                  -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, target.uuidString, -1, transient)
        sqlite3_step(stmt)
    }
}
