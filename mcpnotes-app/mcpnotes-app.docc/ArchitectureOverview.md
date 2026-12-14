# Architecture Overview

How the app is layered, what owns what, and how the three build targets fit together.

## Overview

The app follows MVVM with strict one-directional dependencies:

```
Views  →  View models / stores  →  Models and services
```

Views never touch the file system directly, and models and services never import SwiftUI state. The one documented exception is ``ImportSettingsView``, which writes newly imported files straight into the notes folder (see <doc:NoteFileFormatAndStorage>).

Everything lives in a single module, `mcpnotes_app`. There is no shared framework: the MCP server keeps its own private copies of `Note` and `FrontmatterParser`.

### Layers

| Layer | Types | Responsibility |
| --- | --- | --- |
| Models | ``Note``, ``NoteMetadata``, ``SidebarMode`` | Plain value types. ``NoteMetadata`` is everything except the body. |
| Services | ``FileService`` (via ``FileServicing``), ``FrontmatterParser``, ``NoteFilenameValidator``, ``SnippetBuilder``, ``MarkdownPatterns`` | Disk I/O, parsing, pure string utilities. |
| Index | ``NoteIndexing``, ``NoteIndexer`` (macOS), ``NoOpNoteIndexer`` (iOS) | Vector + full-text index, wikilink graph. |
| State | ``NoteStore``, ``EditorViewModel`` | `@Observable` sources of truth for the UI. |
| Views | ``ContentView``, ``SidebarView``, ``NoteEditorView``, … | SwiftUI and the platform text views. |

### Ownership and injection

- ``MCPNotesApp`` creates one ``NoteStore`` and injects it with `.environment(_:)`. Every view reads notes from that single store.
- ``NoteStore`` receives its dependencies through its initializer: an ``FileServicing`` (production: ``FileService``) and a ``NoteIndexing`` (``NoteIndexer`` on macOS, ``NoOpNoteIndexer`` on iOS). Tests inject mocks.
- Each ``NoteEditorView`` owns its own ``EditorViewModel`` as `@State`. The view is given `.id(note.id)` in ``ContentView``, so selecting another note destroys the editor and its view model.

### View hierarchy

```
ContentView (NavigationSplitView)
├── SidebarView                  reads NoteStore, drives selectedNoteID
│   └── NoteListItemView         one row
└── NoteEditorView               owns EditorViewModel, autosaves via NoteStore
    ├── WikilinkPickerView       sheet for inserting [[wikilinks]]
    └── MarkdownEditorView
        └── MarkdownTextViewRepresentable   NSTextView (macOS) / UITextView (iOS)
            └── FrontmatterView             hosted *inside* the text view as a scrolling header
                ├── FilenameEditorView      rename + wikilink cascade
                └── TagsEditorView          tag capsules laid out by FlowLayout

SettingsView (macOS, ⌘,)          RAG, MCP, Storage, Import tabs
WikilinkGraphView (macOS window)  force-directed SpriteKit graph
```

``FrontmatterView`` is not a sibling of the text: it is embedded in the text view's document and scrolls together with the note body. See <doc:MarkdownEditor>.

### Concurrency model

The app target sets `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` and `SWIFT_APPROACHABLE_CONCURRENCY = YES`, so every type is implicitly `@MainActor` unless declared otherwise. The exceptions are the `actor` types: ``NoteIndexer``, ``NoOpNoteIndexer`` and ``XPCNoteEmbedder``. Most disk I/O in ``NoteStore`` runs in plain `Task { }` blocks on the main actor, which is acceptable for small local files.

### Processes

```
┌──────────────── MCP Notes.app ───────────────┐
│ mcpnotes-app ──XPC──► mcpnotes-embeddings.xpc │   (embeds note chunks)
│      │ writes                                  │
│      ▼                                         │
│  notes folder (*.md)   RAG index (app group)   │
│      ▲                       ▲                 │
│      │ reads/writes          │ reads           │
│ mcpnotes-server ──XPC──► embeddings (query)    │
└──────────▲─────────────────────────────────────┘
           │ stdio (MCP)
   Claude / ChatGPT / Codex / OpenCode / LM Studio
```

The app never launches the server. External MCP clients spawn it and talk to it over stdin/stdout. Both processes share the notes folder and the on-disk index. See <doc:MCPServerAndEmbeddingsService>.

## Topics

### Related Articles

- <doc:NoteLifecycleAndDataFlow>
- <doc:PlatformSupport>
- <doc:WorkingInThisCodebase>
