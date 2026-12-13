# Siri & Shortcuts

← [Documentation index](README.md)

MCP Notes provides App Intents, so notes can be used from Siri, Spotlight and the Shortcuts app on macOS and iOS.

| Intent | What it does |
|---|---|
| **Create Note** (`CreateNoteIntent`) | Create a new note |
| **Search Notes** (`SearchNotesIntent`) | Search titles, content and tags |
| **Open Note** (`OpenNoteIntent`) | Open a note in the app |
| **Add to Note** (`AppendToNoteIntent`) | Append text to an existing note |
| **Toggle Note Bookmark** (`ToggleBookmarkIntent`) | Bookmark or unbookmark a note |
| **List Bookmarked Notes** (`ListBookmarkedNotesIntent`) | Return all bookmarked notes |

`MCPNotesShortcuts.swift` registers Siri phrases for these, and `NoteEntity` exposes notes as entities that Shortcuts can pick from.

## How it works

- Intents can run in a **separate background instance** of the app. That's why they don't share memory with the open app.
- They use their own `FileService()` and read notes from disk (`loadAllNotes()`), independently of `NoteStore`.
- Their changes reach the visible app through the normal reload: when the app comes to the foreground, it calls `scheduleExternalReload()` (see [Notes & Storage](storage-and-sync.md#changes-from-outside-the-app)).
- **Open Note** sets `openAppWhenRun`. It stores the target note id in `UserDefaults` (`PendingNoteNavigation`), and the app opens that note the next time it comes to the foreground.

Code: `mcpnotes-app/AppIntents/`. Phrases are localized in `AppShortcuts.xcstrings`.
