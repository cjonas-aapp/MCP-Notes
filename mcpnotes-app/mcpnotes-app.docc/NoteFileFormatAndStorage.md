# Note File Format and Storage

The on-disk format of a note, where the notes folder lives, and which code may write to it.

## Overview

Notes are flat `.md` files in a single folder. There are no subfolders and no database of note content: the files are the database. The filename (without `.md`) is the note's title and the target of `[[wikilinks]]`.

### File format

```
---
uid: 6F1C9A1E-1F7B-4C1B-9E3A-0C9F8D2B7A11
tags: [project, ideas]
bookmarked: true        ← optional; omitted when false
---

Markdown body…
```

- `uid` is a stable `UUID` and becomes ``Note/id``. It survives renames, so it is what the index, navigation history and App Intents key on.
- ``FrontmatterParser`` parses and serializes this block. Keys other than `uid`, `tags` and `bookmarked` are **not preserved** when the note is saved again.
- Images pasted into the editor are saved as separate files in the same folder and embedded with `![[filename]]`.

### Filenames

``NoteFilenameValidator`` uses an allowlist: Unicode letters, digits, space, hyphen, underscore and period, up to 200 characters. It returns a `ValidationResult` (`.valid`, `.empty`, `.tooLong`, `.forbiddenCharacter`) that ``FilenameEditorView`` uses to enable or disable the rename.

### Notes folder resolution

``FileService/notesDirectoryURL`` is resolved in this order:

1. A user-chosen folder (macOS, ``StorageSettingsView``), restored from a security-scoped bookmark.
2. The app's iCloud Drive container, when iCloud is available.
3. A local fallback: `~/Documents/MCP Notes`.

Security-scoped bookmark options are macOS-only; on iOS plain bookmarks are used, and there is no folder picker.

### Who may write files

| Writer | How |
| --- | --- |
| The app's editor and store | Always through ``FileService`` (via ``FileServicing``). Never bypass it. |
| ``ImportSettingsView`` (macOS) | Writes imported notes directly with `String.write(to:atomically:encoding:)`. They are new files and reach ``NoteStore`` through the directory watcher. |
| App Intents | Their own ``FileService`` instance, out of process. |
| `mcpnotes-server` | Its own `NotesService` with a private `FrontmatterParser` copy. |
| iCloud / other editors | Anything; detected by the watchers described in <doc:NoteLifecycleAndDataFlow>. |

Deleting a note through ``FileService`` moves the file to the Trash rather than unlinking it.

### Format compatibility

The server's private `FrontmatterParser` must stay format-compatible with the app's ``FrontmatterParser``. If you change the frontmatter format, change both.

## Topics

### Types

- ``FileServicing``
- ``FileService``
- ``FrontmatterParser``
- ``NoteFilenameValidator``
- ``Note``
- ``NoteMetadata``
