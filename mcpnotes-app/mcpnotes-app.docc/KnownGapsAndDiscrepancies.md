# Known Gaps and Discrepancies

Places where the code differs from older descriptions (such as `CLAUDE.md`), unfinished features, and suspected bugs found while documenting the code.

## Overview

These items were found while writing this documentation (December 2026). The symbol documentation describes the code **as it is**. Treat this list as a backlog: when you fix an item, remove it here.

### Features that are not wired up

- **Related (semantic) search results.** ``SidebarView`` contains the code to request semantic matches (`triggerSemanticSearch()`), but nothing calls it, so the **Related** section never appears.
- **``IndexingDot``** is defined (macOS only) but not used anywhere.
- **Hybrid search in the app.** ``NoteIndexer`` provides ``NoteIndexing/searchBM25Ranked(query:limit:)``, but the app never calls it. Only the server's `RAGSearcher` merges vector and BM25 results.

### Documentation that disagrees with the code

| Older claim | Actual behavior |
| --- | --- |
| The local fallback folder is Application Support | `~/Documents/MCP Notes` (``FileService``) |
| The index lives in Application Support | The `group.mcp-notes` app-group container, `mcpnotes/rag/` |
| Both editor call sites use `.id(note.id)` | Only ``ContentView`` does; the standalone `WindowGroup(for: UUID.self)` doesn't |
| Both platforms reserve header space with an exclusion path | macOS only; iOS uses `textContainerInset.top` |
| Image paste inserts `![](filename)` | It inserts `![[filename]]` |
| ``MCPSettingsView`` supports five clients | There is a sixth: LM Studio (plain field values) |
| `MCPNOTES_DIR` is set by the app | It is set by the MCP client configuration; the app never launches the server |

### Suspected bugs

- **`Task.detached` in ``NoteStore/load()`` may not leave the main actor.** ``FileService`` is implicitly `@MainActor` (the default isolation), so the detached task probably hops back to the main actor, which would defeat the iOS launch-watchdog fix.
- **``FileService/notesDirectoryURL`` is not cached.** Every access can call `url(forUbiquityContainerIdentifier:)`, including on the main thread.
- **``SnippetBuilder``** may trap on queries longer than its context window. It also computes indices on `lowercased()` text and applies them to the original string, which breaks for characters that change length when lowercased (for example "İ").
- **``FrontmatterParser``**: CRLF files fail to parse and are silently skipped; tags containing commas don't round-trip; unknown frontmatter keys are dropped on save.
- **``EditorViewModel``** change detection hashes tags without a separator, so `["ab"]` and `["a", "b"]` collide.
- **``NoteStore/reloadExternalChanges()``** is skipped while a rename is in progress and is not retried afterwards.
- **The server's `NotesService.createNote`** doesn't validate titles with the rules of ``NoteFilenameValidator``.

### Convention violations

- Force unwraps or `try!` outside tests: `NoteIndexer.init` (`.first!`), `indexNoteCore` (dictionary `!`), ``MarkdownPatterns`` (constant regexes), `ImportSettingsView.markdownImageRx`, and the server's `NotesToolHandler.imageWikilinkRegex`.
- ``IndexingDot`` is guarded by both a platform filter and `#if os(macOS)`.
- ``OpenNoteIntent`` uses `openAppWhenRun`, which is deprecated in favor of `supportedModes`.
- `IndexDatabase.clearFTS()` appears to be unused.
