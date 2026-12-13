# Architecture

← [Documentation index](README.md)

## Targets

| Target | Platform | Purpose |
|---|---|---|
| `mcpnotes-app` | macOS, iOS, iPadOS | The SwiftUI app (module `mcpnotes_app`). Contains models, services, view models and all views. There is no separate shared framework. |
| `mcpnotes-embeddings` | macOS | XPC service that runs the embedding model in its own process. See [Search & RAG](search-and-rag.md#embeddings-xpc-service). |
| `mcpnotes-server` | macOS | Stdio MCP server, embedded in the app bundle and launched by MCP clients. See [MCP Server](mcp-server.md). |
| `mcpnotes-appTests` / `mcpnotes-serverTests` | | Unit tests (Swift Testing). |
| `mcpnotes-appUITests` | | UI tests (XCTest, no shared scheme, run from Xcode). |

`mcpnotes-server` does **not** depend on `mcpnotes-app`. It has its own copies of `Note` and `FrontmatterParser`.

## Layers

MVVM with a strict direction: **Views → ViewModels → Models/Services**. Lower layers never reference higher ones.

```
mcpnotes-app/
├── Models/        Note, NoteMetadata, SidebarMode
├── Services/      FileService (+ FileServicing protocol), FrontmatterParser,
│                  Markdown utilities, NoteFilenameValidator, SnippetBuilder
├── NoteIndexer/   NoteIndexer, IndexDatabase, XPCNoteEmbedder, NoOpNoteIndexer, …
├── ViewModels/    NoteStore, EditorViewModel
├── Views/         ContentView, Sidebar/, Editor/, Settings/, WikilinkGraph/
└── AppIntents/    Siri / Shortcuts intents
```

## Data flow

`NoteStore` is the single source of truth. It is an `@Observable` class, created in `mcpnotes_App.swift` and injected with `.environment(...)`. Views read it with `@Environment(NoteStore.self)`.

- `NoteStore.notes` holds **metadata only** (`[NoteMetadata]`) for every note. A note's body is loaded on demand. See [Notes & Storage](storage-and-sync.md#lazy-loading).
- The editor writes changes back through `NoteStore.updateNote(_:)` after a **1-second debounce** (in `EditorViewModel`).
- Re-indexing for semantic search is debounced separately per note (**300 s** by default), so ML work only runs after edits settle.

```
ContentView (NavigationSplitView)
├── SidebarView             reads NoteStore, drives selectedNoteID
│   ├── NoteListItemView    one row
│   └── IndexingDot         macOS-only indexing indicator
└── NoteEditorView          owns EditorViewModel, autosaves to NoteStore
    ├── WikilinkPickerView
    └── MarkdownEditorView
        └── MarkdownTextViewRepresentable   NSTextView / UITextView
            └── FrontmatterView             filename, tags, uid (scrolls with the text)

SettingsView (macOS, ⌘,)        RAG · MCP · Storage · Import tabs
WikilinkGraphView (macOS)       separate window with a force-directed graph
```

## Key types

| Type | Role |
|---|---|
| `NoteStore` | Note list, selection, create/update/rename/delete, directory watching, indexing queue, back/forward navigation. |
| `EditorViewModel` | One per open editor. Owns the autosave task. |
| `FileService` | All disk I/O for notes. Resolves the notes folder (custom → iCloud → local). |
| `FrontmatterParser` | Parses and serializes the YAML frontmatter. |
| `NoteMetadata` | Everything about a note except its body, plus a short `preview`. |
| `NoteIndexer` | macOS-only hybrid search index (vectors + BM25). |
| `MarkdownHighlighter` | Cross-platform syntax highlighting (TextKit 2 attributes). |
| `TextFormatProxy` | Routes toolbar formatting actions to the active text view. |
| `SidebarMode` | `.all`, `.byTag`, `.favorites`. Search is layered on top, not a mode. |

## Concurrency

- The app target sets `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, so types are `@MainActor` by default.
- Quick local file I/O runs in `Task { }` on the main actor.
- Work that can block, such as resolving the iCloud container at launch, runs in `Task.detached`. Otherwise iOS's launch watchdog can kill the app.
- `NoteIndexer` and `XPCNoteEmbedder` are actors.
