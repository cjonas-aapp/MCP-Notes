# Notes & Storage

← [Documentation index](README.md)

## Note file format

Every note is a flat `.md` file (no subfolders) with a YAML frontmatter block:

```markdown
---
uid: 550E8400-E29B-41D4-A716-446655440000
tags: [swift, ideas]
bookmarked: true        # optional, left out when false
---

Markdown body…
```

- The **file name** is the note title.
- The **`uid`** is the stable identity. It survives renames.
- `FrontmatterParser` reads and writes this format. All regular disk I/O goes through `FileService`. The one exception is the importer (`ImportSettingsView`), which writes new files directly.
- Allowed file names (`NoteFilenameValidator`): Unicode letters, digits, space, `-`, `_`, `.`, up to 200 characters.
- Pasted images are saved as files next to the notes and embedded as `![[filename]]`.

## Where notes are stored

`FileService.notesDirectoryURL` resolves the folder in this order:

1. **Custom folder:** chosen in Settings → Storage (macOS) and stored as a security-scoped bookmark.
2. **iCloud Drive:** the app's ubiquity container (`iCloud.mcp-notes`), in its `Documents` folder.
3. **Local fallback:** `~/Documents/MCP Notes` (inside the app sandbox container).

With iCloud, sync between Mac, iPhone and iPad is handled by the operating system. Files that aren't downloaded yet are fetched in parallel when the notes load.

## Lazy loading

- `NoteStore.notes` always holds `NoteMetadata` (no body) for **every** note.
- The full body is loaded on demand (`NoteStore.loadFullNote(_:)` → `FileService.loadNote(at:)`), normally for only the note open in the editor.
- Indexing, the rename cascade and content search each read **one body at a time** and release it right away.
- `FileService.loadAllNotes()` (all bodies at once) is used only by the App Intents, which run in their own process.

## Renaming and wikilinks

Renaming a note (in the editor header or through MCP) renames the file and rewrites every `[[Old Name]]` wikilink in other notes. The other notes are processed one at a time.

## Changes from outside the app

The app notices files changed by the MCP server, iCloud, the App Intents or other apps:

- a **directory watcher** (`DispatchSource`, `.write`/`.link`) for added and removed files
- a **per-file watcher** (`.write`/`.extend`/`.rename`/`.delete`) for edits in place. It is reopened after every write, because an atomic save replaces the file's inode.
- any event triggers `NoteStore.scheduleExternalReload()`. After a 1 s debounce it diffs the metadata on disk against memory, updates the sidebar, removes deleted notes from the index, and schedules reindexing for changed notes.
- every time the app comes to the foreground, the same reload runs (`scenePhase` in `mcpnotes_App.swift`).

## Changing the folder

`StorageSettingsView` (macOS) lets you pick a custom folder or reset to the default. Afterwards it calls `NoteStore.switchDirectory()`, which stops the watchers and reloads everything from the new location.

> A proposal for WebDAV sync and choosing iCloud vs local storage is tracked in [issue #1](https://github.com/sergeydi/MCP-Notes/issues/1). See the [WebDAV sync guide](webdav-sync-guide.md).
