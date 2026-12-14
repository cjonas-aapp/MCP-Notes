import Foundation
import SQLite3
import USearch

/// One `rag_search` hit after fusing vector and BM25 rankings.
struct HybridSearchResult: Sendable {
    /// The note's `uid`.
    let uuid: UUID
    /// Best-chunk cosine similarity (0–1) of the note to the query.
    let vectorScore: Float
    /// 1-based position in the vector ranking.
    let vectorRank: Int
    /// 1-based position in the BM25 ranking; `nil` = not in the BM25 top-N (`limit * 5`).
    let bm25Rank: Int?      // nil = not in BM25 top-N
    /// Reciprocal rank fusion score: `1/(60 + vectorRank) + 1/(60 + (bm25Rank ?? limit * 10))`.
    let hybridScore: Double
}

/// Read-only access to the RAG index for ``NotesToolHandler``.
///
/// Abstracted so tool handlers can be tested with a mock; ``RAGSearcher`` is the production
/// conformance.
protocol RAGSearching: Actor {
    /// Whether the vector index is loaded and non-empty (reloading it first if the app rewrote it).
    /// Index-backed tools fall back to file scans, or return an error, when this is `false`.
    var isReady: Bool { get }
    /// Semantic search: note IDs with best-chunk cosine similarity, highest first.
    func searchRanked(query: String, limit: Int) async throws -> [(uuid: UUID, score: Float)]
    /// Vector results fused with BM25 ranks via reciprocal rank fusion, best first.
    func searchRankedHybrid(query: String, limit: Int) async throws -> [HybridSearchResult]
    /// Every tag with its note count, sorted by tag.
    func allTags() async -> [(tag: String, count: Int)]
    /// Notes with an exact tag, sorted by filename.
    func notes(forTag tag: String) async -> [(uuid: UUID, filename: String)]
    /// Notes that `noteID` links to via resolved wikilinks, sorted by filename.
    func outgoingLinks(from noteID: UUID) async -> [(uuid: UUID, filename: String)]
    /// Notes linking to `noteID`, sorted by filename.
    func incomingLinks(to noteID: UUID) async -> [(uuid: UUID, filename: String)]
}

/// Read-only client of the RAG index built by the main app's `NoteIndexer`, used by the
/// `rag_search`, `list_tags`, `list_notes_by_tag` and `get_note_links` tools.
///
/// Reads `notes.usearch` (USearch HNSW vectors, 384-dim cosine) and `notes-index.db` (SQLite:
/// chunk mappings, FTS5, tags, filenames, links) from `mcpnotes/rag/` in the `group.mcp-notes`
/// app-group container (Application Support fallback) — the same location the app writes, so it
/// is found automatically. The server never writes to the index. The vector index is reloaded
/// whenever the `.usearch` file's modification date changes; SQLite queries open a fresh
/// read-only connection each time, so they always see the app's latest commits.
///
/// **Query embedding.** Queries are embedded with the e5 `"query: "` prefix via the
/// `mcpnotes-embeddings` XPC service. It first connects to the mach service
/// `group.mcp-notes.embeddings`; if that call fails it falls back to the XPC service name
/// `mcpnotes-embeddings` and stays on the fallback until the connection is invalidated. The
/// connection is closed after 60 s of idle so the service process can exit and free its model
/// memory.
///
/// ``currentIndexVersion`` must match the app's `NoteIndexer` index version, otherwise the index
/// is treated as unavailable. **macOS-only.**
actor RAGSearcher: RAGSearching {

    /// multilingual-e5-small embedding dimension; must match the app's index.
    private static let dimensions: UInt32 = 384
    /// Must equal the app's `NoteIndexer.currentIndexVersion`; a mismatch leaves the index unloaded.
    private static let currentIndexVersion = 8

    /// The loaded USearch index (empty if the index is missing or the version mismatches).
    nonisolated(unsafe) private var vectorIndex: USearchIndex = .make(metric: .cos, dimensions: 384, connectivity: 16, quantization: .F32)
    /// Chunk key → note `uid`, loaded from `note_chunks`.
    nonisolated(unsafe) private var keyToUUID: [UInt64: UUID] = [:]
    /// Filesystem path of `notes.usearch`.
    private let indexPath: String
    /// URL of `notes-index.db`.
    private let dbURL: URL
    /// Modification date of `notes.usearch` at last load; a change triggers a reload.
    nonisolated(unsafe) private var indexModDate: Date?
    /// Test-injected embedder replacing the XPC service; `nil` in production.
    private let customEmbedder: ((String) async throws -> [Float])?
    /// The live embeddings XPC connection, if any.
    private var xpcConnection: NSXPCConnection?
    /// The pending 60 s idle-close timer.
    private var idleCloseTask: Task<Void, Never>?
    /// `true` to connect via the mach service `group.mcp-notes.embeddings`; set to `false` after a
    /// failed call (falling back to service name `mcpnotes-embeddings`) and reset on invalidation.
    private var preferMachService = true

    /// Loads the index from the shared app-group RAG directory.
    init() {
        let dir = Self.ragDirectory
        indexPath = dir.appendingPathComponent("notes.usearch").path
        dbURL = dir.appendingPathComponent("notes-index.db")
        customEmbedder = nil
        loadFromSQLite(dbURL: dbURL, indexPath: indexPath)
        indexModDate = (try? FileManager.default.attributesOfItem(atPath: indexPath))?[.modificationDate] as? Date
    }

    /// Loads the index from a custom directory. Used in tests to avoid touching the app container.
    ///
    /// - Parameters:
    ///   - storageDirectory: Directory containing `notes.usearch` and `notes-index.db`.
    ///   - embedder: Optional replacement for XPC embedding.
    init(storageDirectory: URL, embedder: ((String) async throws -> [Float])? = nil) {
        indexPath = storageDirectory.appendingPathComponent("notes.usearch").path
        dbURL = storageDirectory.appendingPathComponent("notes-index.db")
        customEmbedder = embedder
        loadFromSQLite(dbURL: dbURL, indexPath: indexPath)
        indexModDate = (try? FileManager.default.attributesOfItem(atPath: indexPath))?[.modificationDate] as? Date
    }

    /// `true` if the vector index has at least one vector; reloads from disk first if the app has
    /// rewritten `notes.usearch` since the last load.
    var isReady: Bool {
        reloadIfNeeded()
        return vectorIndex.count > 0
    }

    /// Embeds the query and returns notes by best-chunk cosine similarity, highest first.
    ///
    /// Fetches `limit * 5` chunk vectors so enough distinct notes survive grouping.
    ///
    /// - Returns: At most `limit` notes; empty if the index has no vectors.
    /// - Throws: Embedding/XPC errors.
    func searchRanked(query: String, limit: Int) async throws -> [(uuid: UUID, score: Float)] {
        guard vectorIndex.count > 0 else { return [] }
        let queryVector = try await embed("query: \(query)")
        let (keys, distances) = vectorIndex.search(vector: queryVector, count: limit * 5)

        var best: [UUID: Float] = [:]
        for (key, distance) in zip(keys, distances) {
            guard let uuid = keyToUUID[key] else { continue }
            let score = 1 - distance
            if (best[uuid] ?? 0) < score { best[uuid] = score }
        }

        return best.sorted { $0.value > $1.value }
            .prefix(limit)
            .map { (uuid: $0.key, score: $0.value) }
    }

    /// Hybrid search: vector top-`limit` re-ranked by reciprocal rank fusion (k = 60) with the BM25
    /// rank from the top `limit * 5` FTS5 matches.
    ///
    /// Only notes in the vector top-`limit` are candidates; notes missing from the BM25 list get a
    /// penalty rank of `limit * 10`.
    ///
    /// - Returns: At most `limit` results, highest ``HybridSearchResult/hybridScore`` first.
    /// - Throws: Embedding/XPC errors.
    func searchRankedHybrid(query: String, limit: Int) async throws -> [HybridSearchResult] {
        guard vectorIndex.count > 0 else { return [] }
        let vectorResults = try await searchRanked(query: query, limit: limit)
        let vectorMap = Dictionary(uniqueKeysWithValues: vectorResults.enumerated()
            .map { i, h in (h.uuid, (score: h.score, rank: i + 1)) })
        let bm25Map = Dictionary(uniqueKeysWithValues:
            bm25Ranked(query: query, limit: limit * 5).map { ($0.uuid, $0.rank) })
        let k = 60.0
        let penalty = limit * 10
        return vectorMap.keys.compactMap { uuid -> HybridSearchResult? in
            guard let v = vectorMap[uuid] else { return nil }
            let b = bm25Map[uuid]
            return HybridSearchResult(
                uuid: uuid,
                vectorScore: v.score,
                vectorRank: v.rank,
                bm25Rank: b,
                hybridScore: 1.0 / (k + Double(v.rank)) + 1.0 / (k + Double(b ?? penalty))
            )
        }
        .sorted { $0.hybridScore > $1.hybridScore }
        .prefix(limit)
        .map { $0 }
    }

    // MARK: - Private: disk loading

    /// Reloads vectors and key mappings if `notes.usearch`'s modification date changed.
    private func reloadIfNeeded() {
        let attrs = try? FileManager.default.attributesOfItem(atPath: indexPath)
        let current = attrs?[.modificationDate] as? Date
        guard current != indexModDate else { return }
        indexModDate = current
        keyToUUID = [:]
        vectorIndex = USearchIndex.make(metric: .cos, dimensions: Self.dimensions, connectivity: 16, quantization: .F32)
        loadFromSQLite(dbURL: dbURL, indexPath: indexPath)
    }

    /// Loads `notes.usearch` and the chunk-key → UUID mapping, provided the database's
    /// `index_version` matches ``currentIndexVersion`` and the `.usearch` file exists.
    ///
    /// Unlike the app, performs no integrity checks or `pending_removes` replay; stale keys simply
    /// map to no note.
    ///
    /// - Returns: `true` if the index was loaded.
    @discardableResult
    private nonisolated func loadFromSQLite(dbURL: URL, indexPath: String) -> Bool {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { return false }
        defer { sqlite3_close(db) }

        // Verify index version
        var vStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key = 'index_version'", -1, &vStmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(vStmt) }
        guard sqlite3_step(vStmt) == SQLITE_ROW,
              Int(sqlite3_column_int64(vStmt, 0)) == Self.currentIndexVersion,
              FileManager.default.fileExists(atPath: indexPath) else { return false }

        // Load vector index from disk
        vectorIndex.load(path: indexPath)
        let capacity = max(UInt32(vectorIndex.count) + 16, 64)
        vectorIndex.reserve(capacity)

        // Populate chunk-key → UUID mapping
        var cStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT uuid, chunk_key FROM note_chunks", -1, &cStmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(cStmt) }
        while sqlite3_step(cStmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(cStmt, 0),
               let uuid = UUID(uuidString: String(cString: cStr)) {
                let key = UInt64(bitPattern: sqlite3_column_int64(cStmt, 1))
                keyToUUID[key] = uuid
            }
        }
        return true
    }

    /// `mcpnotes/rag` in the `group.mcp-notes` app-group container, or in Application Support if
    /// the group container is unavailable — mirrors the app's `NoteIndexer` default.
    private static var ragDirectory: URL {
        if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.app.ackermann.mcp-notes") {
            return group.appendingPathComponent("mcpnotes/rag")
        }
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return appSupport.appendingPathComponent("mcpnotes/rag")
    }

    /// FTS5 BM25 search over filename, tags and body; returns 1-based ranks, best first.
    private func bm25Ranked(query: String, limit: Int) -> [(uuid: UUID, rank: Int)] {
        let sanitized = sanitizeFTSQuery(query)
        guard !sanitized.isEmpty else { return [] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT uuid, bm25(notes_fts) FROM notes_fts WHERE notes_fts MATCH ? ORDER BY bm25(notes_fts) LIMIT ?",
            -1, &stmt, nil
        ) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, sanitized, -1, transient)
        sqlite3_bind_int64(stmt, 2, Int64(limit))
        var results: [(uuid: UUID, rank: Int)] = []
        var rank = 1
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let cStr = sqlite3_column_text(stmt, 0),
                  let uuid = UUID(uuidString: String(cString: cStr)) else { continue }
            results.append((uuid: uuid, rank: rank))
            rank += 1
        }
        return results
    }

    /// Every tag with its note count from `note_tags`, sorted by tag.
    func allTags() async -> [(tag: String, count: Int)] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT tag, COUNT(*) FROM note_tags GROUP BY tag ORDER BY tag", -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var results: [(tag: String, count: Int)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let cStr = sqlite3_column_text(stmt, 0) else { continue }
            results.append((tag: String(cString: cStr), count: Int(sqlite3_column_int64(stmt, 1))))
        }
        return results
    }

    /// Notes with an exact tag from `note_tags` joined with `note_meta`, sorted by filename.
    func notes(forTag tag: String) async -> [(uuid: UUID, filename: String)] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT nt.uuid, nm.filename FROM note_tags nt JOIN note_meta nm ON nt.uuid = nm.uuid WHERE nt.tag = ? ORDER BY nm.filename",
            -1, &stmt, nil
        ) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, tag, -1, transient)
        var results: [(uuid: UUID, filename: String)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let uuidCStr = sqlite3_column_text(stmt, 0),
                  let uuid = UUID(uuidString: String(cString: uuidCStr)),
                  let filenameCStr = sqlite3_column_text(stmt, 1) else { continue }
            results.append((uuid: uuid, filename: String(cString: filenameCStr)))
        }
        return results
    }

    /// Resolved wikilink targets of `noteID` from `note_links`, sorted by filename.
    func outgoingLinks(from noteID: UUID) async -> [(uuid: UUID, filename: String)] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, """
            SELECT nl.target_uid, nm.filename
            FROM note_links nl JOIN note_meta nm ON nl.target_uid = nm.uuid
            WHERE nl.source_uid = ? ORDER BY nm.filename
            """, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, noteID.uuidString, -1, transient)
        var results: [(uuid: UUID, filename: String)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let uuidCStr = sqlite3_column_text(stmt, 0),
                  let uuid = UUID(uuidString: String(cString: uuidCStr)),
                  let filenameCStr = sqlite3_column_text(stmt, 1) else { continue }
            results.append((uuid: uuid, filename: String(cString: filenameCStr)))
        }
        return results
    }

    /// Notes whose wikilinks resolve to `noteID`, sorted by filename.
    func incomingLinks(to noteID: UUID) async -> [(uuid: UUID, filename: String)] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, """
            SELECT nl.source_uid, nm.filename
            FROM note_links nl JOIN note_meta nm ON nl.source_uid = nm.uuid
            WHERE nl.target_uid = ? ORDER BY nm.filename
            """, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, noteID.uuidString, -1, transient)
        var results: [(uuid: UUID, filename: String)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let uuidCStr = sqlite3_column_text(stmt, 0),
                  let uuid = UUID(uuidString: String(cString: uuidCStr)),
                  let filenameCStr = sqlite3_column_text(stmt, 1) else { continue }
            results.append((uuid: uuid, filename: String(cString: filenameCStr)))
        }
        return results
    }

    /// Strips FTS5 operator characters and collapses whitespace (same as the app's `IndexDatabase`).
    private func sanitizeFTSQuery(_ raw: String) -> String {
        let stripped = raw.unicodeScalars.filter { !"\"*()-^:\\".contains(Character($0)) }
        return String(String.UnicodeScalarView(stripped))
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    // MARK: - Private: embedding

    /// Embeds via the test embedder if injected, otherwise via XPC — retrying once over the
    /// `mcpnotes-embeddings` service name if the mach-service attempt fails.
    ///
    /// - Throws: The error from the fallback attempt (or the first error if already on the fallback).
    private func embed(_ text: String) async throws -> [Float] {
        if let custom = customEmbedder { return try await custom(text) }
        do {
            return try await xpcEmbed(text)
        } catch {
            guard preferMachService else { throw error }
            preferMachService = false
            closeXPCConnection()
            return try await xpcEmbed(text)
        }
    }

    /// Performs one embedding round-trip over the current XPC connection.
    ///
    /// - Throws: The XPC error, or ``EmbeddingError/xpcFailed`` if the proxy cast fails or the
    ///   service replies `nil`.
    private func xpcEmbed(_ text: String) async throws -> [Float] {
        let conn = activeXPCConnection()
        return try await withCheckedThrowingContinuation { cont in
            let rawProxy = conn.remoteObjectProxyWithErrorHandler { error in
                cont.resume(throwing: error)
            }
            guard let proxy = rawProxy as? any EmbeddingXPCProtocol else {
                cont.resume(throwing: EmbeddingError.xpcFailed)
                return
            }
            proxy.embed(text: text) { data in
                guard let data else {
                    cont.resume(throwing: EmbeddingError.xpcFailed)
                    return
                }
                let floats = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                cont.resume(returning: floats)
            }
        }
    }

    /// Re-arms the idle timer and returns the existing connection, or opens one using the
    /// mach service or service name depending on ``preferMachService``.
    private func activeXPCConnection() -> NSXPCConnection {
        scheduleConnectionClose()
        if let conn = xpcConnection { return conn }
        let conn = preferMachService
            ? NSXPCConnection(machServiceName: "group.app.ackermann.mcp-notes.embeddings")
            : NSXPCConnection(serviceName: "mcpnotes-embeddings")
        conn.remoteObjectInterface = NSXPCInterface(with: EmbeddingXPCProtocol.self)
        conn.invalidationHandler = { [weak self] in
            Task { [weak self] in await self?.handleXPCInvalidated() }
        }
        conn.resume()
        xpcConnection = conn
        return conn
    }

    /// Restarts the 60 s idle timer that closes the XPC connection.
    private func scheduleConnectionClose() {
        idleCloseTask?.cancel()
        idleCloseTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            await self?.closeXPCConnection()
        }
    }

    /// Invalidates and drops the current XPC connection.
    private func closeXPCConnection() {
        xpcConnection?.invalidate()
        xpcConnection = nil
        idleCloseTask = nil
    }

    /// Clears connection state after invalidation and re-enables the mach-service preference.
    private func handleXPCInvalidated() {
        xpcConnection = nil
        idleCloseTask = nil
        preferMachService = true
    }

}
