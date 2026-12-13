# Search & RAG

← [Documentation index](README.md)

## Sidebar search

Search uses the native `.searchable` field and works in any sidebar mode (All / By Tags / Favorites). While the search text is not empty, the sidebar shows three result groups:

| Group | Source | Platforms |
|---|---|---|
| **Title** | File name contains the query | macOS, iOS |
| **Content** | Body or tags contain the query (`NoteStore.searchNoteBodies`, debounced 300 ms; reads one note body at a time) | macOS, iOS |
| **Related** | Semantic matches from the RAG index, shown with a similarity % | macOS only, and only when RAG is enabled |

Content matches show a snippet around the hit with the match in bold (`SnippetBuilder`).

## RAG (semantic search), macOS only

Enable it in **Settings → RAG**. The first time, this downloads the embedding model (about 115 MB).

`NoteIndexer` (an actor in `mcpnotes-app/NoteIndexer/`) builds a **hybrid index**:

- **Vectors:** each note is split into chunks (file name, tags, paragraphs). Every chunk is embedded with [multilingual-e5-small](https://huggingface.co/intfloat/multilingual-e5-small) (384 dimensions) and stored in a [USearch](https://github.com/unum-cloud/USearch) index (cosine similarity). It works across languages.
- **Keywords:** SQLite **FTS5** with BM25 ranking.
- Search results combine both rankings.

### Keeping the index up to date

- **Incremental:** an MD5 hash per note; unchanged notes are skipped without running the model.
- **Debounced:** edits schedule reindexing per note after **300 s** of no further changes (`scheduleIndexing(for:)`). New notes are indexed right away.
- **One note at a time:** a queue worker loads each body, indexes it, and releases it.
- **Crash-safe:** deletions are first written to a `pending_removes` table. On startup the index runs integrity checks and rebuilds itself if something is inconsistent. The user then sees a "Search Index Rebuilt" alert.
- **Full rebuild:** the button in Settings → RAG clears the index and reindexes everything.

## Embeddings XPC service

The model does not run inside the app process. It runs in the **`mcpnotes-embeddings`** XPC service (`Contents/XPCServices/mcpnotes-embeddings.xpc`):

1. On the first embedding request, `XPCNoteEmbedder` opens an `NSXPCConnection`, and the service loads the model (CoreML).
2. After **60 s** without requests, the app closes the connection and the service process exits. The OS then frees all model memory (about 450 MB).
3. The next request starts the service again; the model loads from the CoreML cache, without a new download.

The XPC protocol (`EmbeddingXPCProtocol`) exists in three copies: in the service, in the app and in the MCP server. Keep them in sync.

## iOS

iOS has no RAG: `NoOpNoteIndexer` replaces the real indexer, and the "Related" group never appears. Title and content search work as on macOS.
