# ``mcpnotes_app``

A Markdown notes app for macOS, iPhone and iPad that exposes its notes to AI assistants through a bundled MCP server and an on-device semantic search index.

@Metadata {
    @DisplayName("MCP Notes")
}

## Overview

MCP Notes stores every note as a plain `.md` file with a small YAML frontmatter block in one flat folder (iCloud Drive, a user-chosen folder, or a local fallback). The SwiftUI app edits those files. On macOS it also maintains a hybrid vector + full-text index so that external MCP clients (Claude Desktop, Claude Code, ChatGPT Desktop, Codex, OpenCode, LM Studio) can search notes semantically through the separate `mcpnotes-server` executable.

The Xcode project contains three code targets. Only `mcpnotes-app` is documented here as symbols; the other two are described in <doc:MCPServerAndEmbeddingsService>.

| Target | Kind | Platforms | Purpose |
| --- | --- | --- | --- |
| `mcpnotes-app` (module `mcpnotes_app`) | SwiftUI app | macOS, iOS, iPadOS | UI, models, file I/O, indexing, App Intents. |
| `mcpnotes-embeddings` | XPC service | macOS | Runs the multilingual-e5-small embedding model in a separate process. |
| `mcpnotes-server` | Command-line executable | macOS | stdio MCP server spawned by external AI clients. |

### Where to start

- New to the codebase? Read <doc:ArchitectureOverview>, then <doc:NoteLifecycleAndDataFlow>.
- An AI agent about to change code? Read <doc:WorkingInThisCodebase> first: it lists the invariants that are easy to break.
- Looking for a specific type? Use the Topics below; each type's page explains its role, ownership, isolation and platform availability.

## Topics

### Essentials

- <doc:ArchitectureOverview>
- <doc:WorkingInThisCodebase>
- <doc:NoteLifecycleAndDataFlow>
- <doc:KnownGapsAndDiscrepancies>

### Subsystems

- <doc:NoteFileFormatAndStorage>
- <doc:SearchAndSemanticIndexing>
- <doc:MarkdownEditor>
- <doc:PlatformSupport>
- <doc:MCPServerAndEmbeddingsService>
- <doc:AppIntentsAndShortcuts>
- <doc:Testing>

### App Entry Point

- ``MCPNotesApp``
- ``ContentView``

### Models

- ``Note``
- ``NoteMetadata``
- ``SidebarMode``

### State and View Models

- ``NoteStore``
- ``IndexingState``
- ``BodySearchMatch``
- ``EditorViewModel``

### File Storage

- ``FileServicing``
- ``FileService``
- ``FrontmatterParser``
- ``NoteFilenameValidator``

### Markdown Utilities

- ``MarkdownToken``
- ``MarkdownPatterns``
- ``MarkdownListContinuation``
- ``SnippetBuilder``

### Semantic Index (macOS)

- ``NoteIndexing``
- ``NoteIndexer``
- ``NoOpNoteIndexer``
- ``IndexDatabase``
- ``NoteEmbedding``
- ``XPCNoteEmbedder``
- ``EmbeddingXPCProtocol``

### Sidebar

- ``SidebarView``
- ``NoteListItemView``
- ``IndexingDot``

### Editor

- ``NoteEditorView``
- ``MarkdownEditorView``
- ``MarkdownTextViewRepresentable``
- ``MarkdownHighlighter``
- ``TextFormatProxy``
- ``FrontmatterView``
- ``FilenameEditorView``
- ``TagsEditorView``
- ``FlowLayout``
- ``WikilinkPickerView``

### Settings (macOS)

- ``SettingsView``
- ``RAGSettingsView``
- ``MCPSettingsView``
- ``MCPClient``
- ``StorageSettingsView``
- ``ImportSettingsView``

### Wikilink Graph (macOS)

- ``WikilinkGraphView``
- ``GraphSKView``
- ``GraphSKScene``

### App Intents and Shortcuts

- ``MCPNotesShortcuts``
- ``NoteEntity``
- ``NoteEntityQuery``
- ``CreateNoteIntent``
- ``AppendToNoteIntent``
- ``OpenNoteIntent``
- ``SearchNotesIntent``
- ``ListBookmarkedNotesIntent``
- ``ToggleBookmarkIntent``
- ``PendingNoteNavigation``
