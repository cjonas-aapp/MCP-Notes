# Testing

How the test targets are organized and how to run them.

## Overview

Unit tests use **Swift Testing** (`import Testing`, `@Suite`, `@Test`, `#expect`), with one suite per component. Only the UI tests use XCTest.

| Target | Scheme | Covers |
| --- | --- | --- |
| `mcpnotes-appTests` | `mcpnotes-appTests` | ``NoteStore``, ``EditorViewModel``, ``SidebarMode``, ``NoteIndexer`` (several suites) |
| `mcpnotes-serverTests` | `mcpnotes-serverTests` | `NotesToolHandler`, `RAGSearcher` |
| `mcpnotes-appUITests` | none shared (run from Xcode) | Launch and UI smoke tests |

```bash
xcodebuild test -project mcpnotes-mac.xcodeproj -scheme mcpnotes-appTests -destination 'platform=macOS'
xcodebuild test -project mcpnotes-mac.xcodeproj -scheme mcpnotes-serverTests -destination 'platform=macOS'
# single test
xcodebuild test -project mcpnotes-mac.xcodeproj -scheme mcpnotes-appTests \
  -destination 'platform=macOS' -only-testing:mcpnotes-appTests/MySuite/myTest
```

### Test doubles

- `NoteStoreTests.swift` defines `MockFileService` (an in-memory ``FileServicing``) and `MockNoteIndexer` (a ``NoteIndexing`` that records calls in `indexNoteCalledWith`, `indexNoteIfChangedCalledWith`, `removeNoteCalledWith` and `indexAllCalledWith`).
- Tests that assert on indexing must create the store with `NoteStore(..., indexDebounceDuration: .zero)`. With the 300 s default, nothing is enqueued while the test runs.
- `MockNoteEmbedder` (a ``NoteEmbedding``) returns deterministic hash-based unit vectors. Use `NoteIndexer(storageDirectory: tmp, embedder: MockNoteEmbedder())` for fast indexer tests.

### Real-model tests

`NoteIndexerIntegrationTests` (and one test in `NoteIndexerIncrementalSyncTests` that checks semantic ranking) use the real XPC embedder. The first run downloads the ~115 MB model, so these tests use `.timeLimit(.minutes(5))`.

### Platform filtering in tests

Indexer test suites are filtered to macOS in the test target, the same way as the source files (see <doc:PlatformSupport>). They can therefore run only on a macOS destination.
