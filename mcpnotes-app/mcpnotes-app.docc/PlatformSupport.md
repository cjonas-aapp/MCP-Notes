# Platform Support

What runs on macOS, iPhone and iPad, and how platform-specific code is separated.

## Overview

`mcpnotes-app` builds for macOS and iOS (`TARGETED_DEVICE_FAMILY = 1,2`: iPhone and iPad). `mcpnotes-server` and `mcpnotes-embeddings` are macOS-only. iPhone and iPad currently share one layout; nothing branches on `userInterfaceIdiom` or size class yet.

### macOS-only features

- Semantic index and RAG (``NoteIndexer`` and its embedding stack). iOS uses ``NoOpNoteIndexer``, and there is no UI to enable `ragEnabled` there.
- The Settings window (``SettingsView`` and its tabs), including Markdown and Apple Notes import.
- The wikilink graph window (``WikilinkGraphView``).
- The MCP server and the embeddings XPC service.

### How platforms are separated

Platform-specific **files** are excluded per platform in `project.pbxproj` with `PBXFileSystemSynchronizedBuildFileExceptionSet.platformFiltersByRelativePath`, rather than with `#if os()`. The excluded file is not compiled at all on the other platform.

| Only on macOS | Only on iOS |
| --- | --- |
| `NoteIndexer/{EmbeddingXPCProtocol, IndexDatabase, NoteEmbedding, NoteIndexer, XPCNoteEmbedder}.swift` | `Views/Editor/MarkdownTextViewRepresentable+iOS.swift` |
| `Views/Settings/*`, `Views/WikilinkGraph/*`, `Views/Sidebar/IndexingDot.swift` | `Views/Editor/FilenameEditorView+iOS.swift` |
| `Views/Editor/MarkdownTextViewRepresentable+macOS.swift`, `Views/Editor/FilenameEditorView+macOS.swift` | |

Small differences inside shared files still use `#if os(macOS)`, for example choosing ``NoteIndexer`` or ``NoOpNoteIndexer`` in ``MCPNotesApp``, or the bookmark options in ``FileService``.

> Tip: New Swift files in a target folder are added automatically to **both** platforms because of `PBXFileSystemSynchronizedRootGroup`. Add a platform filter only if the file must not compile on one platform.

### Paired implementations

Two views come in matching `+macOS` / `+iOS` files with the same type name and initializer, so their callers stay platform-agnostic: ``MarkdownTextViewRepresentable`` and ``FilenameEditorView``.

### Bundle and link differences

- iOS uses `mcpnotes-app-iOS.entitlements` (iCloud keys only). macOS uses `mcpnotes-app-macOS.entitlements` (App Sandbox, Apple Events, and so on).
- The `Embeddings`, `MCP`, `MLTensorUtils` and `USearch` frameworks are linked on macOS only.
- The embedded XPC service and server executable are filtered to macOS on **both** their Copy Files build-file entries **and** their target dependencies. Filtering only one still produced iOS bundles that App Store Connect rejected.

### iOS launch watchdog

Anything on the launch path that may touch iCloud (`url(forUbiquityContainerIdentifier:)`) must stay off the main thread. Otherwise iOS kills the app with `0x8BADF00D` before it renders. This is why ``NoteStore/load()`` uses `Task.detached`.

## Topics

### Platform-Specific Types

- ``NoOpNoteIndexer``
- ``MarkdownTextViewRepresentable``
- ``FilenameEditorView``
