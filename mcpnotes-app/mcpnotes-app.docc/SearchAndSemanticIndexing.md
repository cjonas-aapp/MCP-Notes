# Search and Semantic Indexing

The macOS-only hybrid index (vectors + full-text + wikilink graph) and how it stays in sync with the notes folder.

## Overview

``NoteIndexer`` is an `actor` behind the ``NoteIndexing`` protocol. On iOS, ``NoOpNoteIndexer`` takes its place; iOS search is title and content match only.

The index stores, for each note:

- **Vectors**: the note is split into chunks, each embedded to a 384-dimensional vector by multilingual-e5-small, and stored in a USearch HNSW index with cosine distance.
- **Full text**: an SQLite FTS5 table queried with BM25 ranking (``NoteIndexing/searchBM25Ranked(query:limit:)``).
- **Wikilinks**: outgoing `[[links]]` resolved to note IDs. These feed the backlinks and ``WikilinkGraphView`` (``NoteIndexing/outgoingLinks(from:)``, ``NoteIndexing/incomingLinks(to:)``, ``NoteIndexing/allLinks()``).
- **Bookkeeping**: an MD5 hash of each note's body and sorted tags, plus tag and metadata tables, all in ``IndexDatabase``.

### Where the index lives

`mcpnotes/rag/` inside the `group.mcp-notes` app-group container (falling back to Application Support). The MCP server reads the same files, which is why the location is an app group.

### Embedding

``NoteIndexer`` delegates embedding to an injected ``NoteEmbedding``:

- **Production**: ``XPCNoteEmbedder`` connects to the `mcpnotes-embeddings` XPC service on first use and closes the connection after **60 s idle**. When its last connection goes away the service calls `exit(0)`, so the OS reclaims the ~450 MB of CoreML/Metal memory. The model reloads quickly from the CoreML cache on the next call.
- **Tests**: `MockNoteEmbedder` produces deterministic hash-based vectors with no ML.

### Incremental sync

``NoteIndexing/indexNoteIfChanged(_:)`` compares the note's MD5 (body + sorted tags) and filename with the stored values, and skips the embedding entirely when nothing changed. This makes the frequent reschedules from ``NoteStore`` cheap.

### Crash safety

- ``NoteIndexing/removeNote(id:)`` writes to a `pending_removes` table **synchronously** before touching the vector index.
- Saves to the `.usearch` file are deferred by about 3 seconds and protected by a dirty flag.
- On cold start, ``NoteIndexing/loadFromDisk()`` returns `true` (a full reindex is needed) when any of these checks fails:
  1. The dirty flag is set, meaning the previous save was interrupted.
  2. The `.usearch` file header claims more vectors than keys were ever assigned. This is validated **before** loading, because USearch raises an uncatchable `NSException` on corrupt input.
  3. The loaded index has no active vectors. USearch would keep a stale HNSW entry point, and `add()` would crash.
  4. The chunk mappings reference keys beyond what the vector file contains (an interrupted `indexAll`).
  5. The vector file has active vectors but the database has no mappings (a removal whose deferred save was cancelled).
  6. A mismatch remains after `pending_removes` has been applied.
- A version mismatch or a missing vector file causes a clean start.
- `saveToDisk()` clears `pending_removes` only after the vector file has been persisted, so the whole sequence is idempotent across crashes.

> Warning: Upgrading the USearch package may change its file header layout. Bump `currentIndexVersion` when you do.

### Querying

- In the app, ``NoteStore/searchRanked(query:limit:)`` returns vector-similarity scores.
- The **true hybrid** search (vector + BM25 merged by reciprocal-rank fusion, k = 60) is implemented in the server's `RAGSearcher` for the `rag_search` MCP tool. See <doc:MCPServerAndEmbeddingsService>.

> Note: The index format is versioned. `RAGSearcher` in the server keeps its own copy of the version number (`currentIndexVersion`), which must be bumped together with ``NoteIndexer``'s.

### Settings

``RAGSettingsView`` toggles RAG (`ragEnabled`) and offers **Reindex all** (``NoteStore/reindexAll()``). ``NoteStore/indexingState`` reports progress (``IndexingState``).

## Topics

### Index

- ``NoteIndexing``
- ``NoteIndexer``
- ``NoOpNoteIndexer``
- ``IndexDatabase``

### Embedding

- ``NoteEmbedding``
- ``XPCNoteEmbedder``
- ``EmbeddingXPCProtocol``

### Text Search Helpers

- ``SnippetBuilder``
- ``MarkdownPatterns``
