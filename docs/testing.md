# Testing

← [Documentation index](README.md)

## Frameworks

- Unit tests use **Swift Testing** (`import Testing`, `@Suite`, `@Test`, `#expect`), not XCTest.
- UI tests (`mcpnotes-appUITests`) use XCTest. They have no shared scheme, so run them from Xcode.
- One `@Suite` per component.

```swift
import Testing
@testable import mcpnotes_app

@Suite struct NoteFilenameValidatorTests {
    @Test func rejectsSlash() {
        #expect(NoteFilenameValidator.validate("a/b") == .forbiddenCharacter)
    }
}
```

## Running tests

In Xcode, press **⌘U** for all tests, or click the ◇ next to a test or suite.

```bash
xcodebuild test -project mcpnotes-mac.xcodeproj -scheme mcpnotes-appTests -destination 'platform=macOS'
```
Runs all app unit tests on macOS.

```bash
xcodebuild test -project mcpnotes-mac.xcodeproj -scheme mcpnotes-appTests -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M4)'
```
Runs the app unit tests in an iOS simulator. macOS-only suites are left out automatically.

```bash
xcodebuild test -project mcpnotes-mac.xcodeproj -scheme mcpnotes-serverTests -destination 'platform=macOS'
```
Runs the MCP server tests.

```bash
xcodebuild test -project mcpnotes-mac.xcodeproj -scheme mcpnotes-appTests \
  -destination 'platform=macOS' -only-testing:mcpnotes-appTests/NoteStoreTests/myTestMethod
```
Runs a single test. The pattern is `Target/Suite/test`; leave out `/test` to run a whole suite.

## Test suites

| File | Covers | Notes |
|---|---|---|
| `NoteStoreTests.swift` | `NoteStore` | Uses `MockFileService` and `MockNoteIndexer`, no disk I/O |
| `EditorViewModelTests.swift` | Autosave and debounce | |
| `SidebarModeTests.swift` | `SidebarMode` | |
| `NoteIndexer*Tests.swift` | Indexing, BM25, wikilinks, incremental sync, recovery | macOS only; use `MockNoteEmbedder` |
| `NoteIndexerIntegrationTests.swift` | Real embeddings through XPC | macOS only, slow; downloads the model (about 115 MB) once; `.timeLimit(.minutes(5))` |
| `NotesToolHandlerTests.swift`, `RAGSearcherTests.swift` | MCP server | `mcpnotes-serverTests` scheme |

## Mocks

Mocks are hand-written classes that implement the same protocol as the real type:

- **`MockFileService`** (`FileServicing`) keeps notes in memory.
- **`MockNoteIndexer`** (`NoteIndexing`) records calls in `indexNoteCalledWith`, `indexNoteIfChangedCalledWith`, `removeNoteCalledWith`, `indexAllCalledWith`.
- **`MockNoteEmbedder`** (`NoteEmbedding`) returns deterministic vectors from a hash, with no ML, in milliseconds. Use it like this: `NoteIndexer(storageDirectory: tmp, embedder: MockNoteEmbedder())`.

## Pitfalls

- Indexing is debounced for 300 s by default. Tests that check indexing must create the store with `NoteStore(..., indexDebounceDuration: .zero)`.
- While tests run, the app shows no UI (`isRunningTests` in `mcpnotes_App.swift`). This avoids crashes in system frameworks before the test runner connects.
- No force-unwrap (`!`) in app code; in tests it's allowed.
