# Platforms: macOS, iOS & iPadOS

← [Documentation index](README.md)

`mcpnotes-app` is one target that builds for macOS, iPhone and iPad. iPhone and iPad currently share the same layout; there's no phone-specific layout yet.

## Feature matrix

| Feature | macOS | iOS / iPadOS |
|---|:-:|:-:|
| Notes, editor, tags, bookmarks, wikilinks | ✓ | ✓ |
| Title and content search | ✓ | ✓ |
| iCloud sync | ✓ | ✓ |
| Siri & Shortcuts | ✓ | ✓ |
| Semantic search (RAG), "Related" results | ✓ | – |
| MCP server | ✓ | – |
| Settings window (RAG, MCP, Storage, Import) | ✓ | – |
| Wikilink graph window | ✓ | – |
| Custom notes folder | ✓ | – |
| Import from Apple Notes / Markdown folder | ✓ | – |

## Platform filtering

There are two ways to write platform-specific code:

1. **Whole files** (the main approach): the file is excluded from the other platform in `project.pbxproj`, through `platformFiltersByRelativePath` in a `PBXFileSystemSynchronizedBuildFileExceptionSet` (`(macos, )` or `(ios, )`). The file is then not compiled at all on the other platform.
2. **Small differences inside a shared file:** `#if os(macOS) … #else … #endif`.

**macOS-only files:**
- `NoteIndexer/` except `NoOpNoteIndexer.swift` and `NoteIndexing.swift`
- all of `Views/Settings/` and `Views/WikilinkGraph/`
- `Views/Sidebar/IndexingDot.swift`
- `Views/Editor/MarkdownTextViewRepresentable+macOS.swift` and `FilenameEditorView+macOS.swift`

**iOS-only files:**
- `Views/Editor/MarkdownTextViewRepresentable+iOS.swift` and `FilenameEditorView+iOS.swift`

Some test suites (indexer, embeddings) are filtered to macOS the same way.

**Split implementations:** `MarkdownTextViewRepresentable` and `FilenameEditorView` each have a `+macOS` and a `+iOS` file. Both define the same type with the same parameters, so the shared code above them is the same on both platforms.

## iOS specifics

- `NoOpNoteIndexer` replaces the real indexer. It is chosen with `#if os(macOS)` in `mcpnotes_App.swift`.
- The frameworks `Embeddings`, `MCP`, `MLTensorUtils` and `USearch` are linked on macOS only.
- The embeddings XPC service and the MCP server are copied into the **macOS** app only. Both the copy step and the target dependency are filtered; filtering only one of them breaks App Store uploads.
- **Entitlements:** `mcpnotes-app-iOS.entitlements` (iCloud only) vs `mcpnotes-app-macOS.entitlements` (sandbox, Apple Events, network, iCloud, app group).
- **Launch:** loading notes at startup runs in `Task.detached`. Resolving the iCloud container can block for a long time, and if that happens on the main thread, iOS kills the app after about 20 s (`0x8BADF00D`).

## macOS specifics

- **App Sandbox** with security-scoped bookmarks for custom folders.
- **Apple Notes import** uses `NSAppleScript`. On macOS 26 it needs both `automation.apple-events` and `temporary-exception.apple-events` (for `com.apple.Notes`). Scripts must run on the main thread and address Notes by bundle id.
- **Wikilink graph:** a SpriteKit force-directed graph (`GraphSKScene`) in its own window.
