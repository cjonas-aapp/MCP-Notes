# Working in This Codebase

A checklist for humans and AI agents before changing code: conventions, invariants that are easy to break, and where to make common changes.

## Overview

This article is deliberately terse. Each rule links to the article or type that explains why it exists. Read the type-level documentation of anything you touch: important invariants are repeated there.

### Conventions

- **Layering**: Views → ``NoteStore`` / ``EditorViewModel`` → models and services. No reverse dependencies, and views must not do file I/O.
- **Concurrency**: the app target defaults to `@MainActor`. Only the index and embedder are `actor`s. Prefer `async`/`await`; do not use Combine.
- **No force unwraps** (`!`, `try!`) outside tests. Some old exceptions exist; see <doc:KnownGapsAndDiscrepancies>.
- **Tests** use Swift Testing (`@Suite`, `@Test`, `#expect`), with one suite per component. See <doc:Testing>.
- **Platform code**: exclude whole files per platform in `project.pbxproj` rather than wrapping them in `#if os()`. See <doc:PlatformSupport>.
- **Documentation**: every type gets a `///` summary and discussion (role, owner, isolation, platform, invariants). Update the matching article in this catalog when behavior changes.

### Invariants you must not break

| Invariant | Why | Details |
| --- | --- | --- |
| At most one full note body in memory | Large vaults | <doc:NoteLifecycleAndDataFlow> |
| All app file writes go through ``FileService`` | Watchers, index and metadata stay consistent | <doc:NoteFileFormatAndStorage> |
| Re-open the per-file watcher after every write | Atomic writes swap the inode | <doc:NoteLifecycleAndDataFlow> |
| Schedule indexing (300 s debounce); don't index directly | ML cost | ``NoteStore`` |
| iCloud and other blocking Foundation calls stay off the main thread at launch | iOS watchdog `0x8BADF00D` | <doc:PlatformSupport> |
| `EmbeddingXPCProtocol` is identical in 3 places | XPC interface mismatch | <doc:MCPServerAndEmbeddingsService> |
| Index version matches between `NoteIndexer` and `RAGSearcher` | The server reads the app's index | <doc:SearchAndSemanticIndexing> |
| The server's frontmatter parser is compatible with the app's | Both write the same files | <doc:NoteFileFormatAndStorage> |
| The four macOS TextKit 2 scroll fixes | Scroller jumps, CPU use, freezes | <doc:MarkdownEditor> |
| `flowFillsRemainingWidth` is the outermost modifier | `Layout` reads only direct subviews | ``FlowLayout`` |
| Paths in MCP snippets are quoted or escaped | The app path contains spaces | ``MCPSettingsView`` |
| Both `+macOS` and `+iOS` editors stay in feature parity | Shared interface, separate code | <doc:MarkdownEditor> |

### Where to make common changes

| Task | Start here |
| --- | --- |
| Add a frontmatter field | ``Note``, ``NoteMetadata``, ``FrontmatterParser``, the server's `FrontmatterParser.swift` and `Note.swift`, and ``NoteStore/reloadExternalChanges()`` (diff keys) |
| Add a note operation (for example duplicate) | ``FileServicing`` + ``FileService`` → ``NoteStore`` → view. Extend `MockFileService` in the tests. |
| Add a sidebar mode | ``SidebarMode`` (label, symbol, title) → ``SidebarView``. Update `SidebarModeTests`. |
| Add Markdown syntax highlighting | ``MarkdownPatterns`` / ``MarkdownToken`` → ``MarkdownHighlighter``. Check both platforms. |
| Add a toolbar format action | ``NoteEditorView`` toolbar → ``TextFormatProxy``. Both representables register handlers. |
| Add a settings tab (macOS) | A new view in `Views/Settings/` (already filtered to macOS) → ``SettingsView``. |
| Add an MCP tool | `mcpnotes-server/NotesToolHandler.swift` (tool list and dispatch) → `NotesService.swift`. Add tests in `NotesToolHandlerTests`. |
| Add an MCP client to the setup screen | ``MCPClient`` in ``MCPSettingsView``. |
| Add a Shortcut | A new `AppIntent` in `AppIntents/` → ``MCPNotesShortcuts`` → `AppShortcuts.xcstrings`. |
| Change the index schema | ``IndexDatabase``, ``NoteIndexer`` and the server's `RAGSearcher`. Bump the index version in both. |
| Support a new storage backend (for example WebDAV) | ``FileServicing`` is the seam; also see ``StorageSettingsView`` and the folder watching in ``NoteStore``. |

### Building and verifying

```bash
xcodebuild -project mcpnotes-mac.xcodeproj -scheme mcpnotes-app -destination 'platform=macOS' build
xcodebuild -project mcpnotes-mac.xcodeproj -scheme mcpnotes-app -destination 'generic/platform=iOS Simulator' build
xcodebuild docbuild -project mcpnotes-mac.xcodeproj -scheme mcpnotes-app -destination 'platform=macOS'
```

Build **both** platforms after touching shared files. A symbol that exists on only one platform breaks the other.
