# Note Lifecycle and Data Flow

How a note gets from disk into the UI, how edits are saved, and how changes made by other processes come back in.

## Overview

``NoteStore`` is the single source of truth. Its ``NoteStore/notes`` array holds a ``NoteMetadata`` for **every** note, always. A note's full ``Note/body`` is loaded on demand and is expected to be in memory for at most one note at a time.

### Launch

1. ``MCPNotesApp`` creates the ``NoteStore`` and calls ``NoteStore/load()``.
2. `load()` reads metadata for every file via ``FileServicing/loadAllNotesMetadata()``. That call runs inside `Task.detached` because resolving the iCloud container (`FileManager.url(forUbiquityContainerIdentifier:)`) can block for a long time on first access. On iOS, blocking the main thread during scene creation trips the launch watchdog (`0x8BADF00D`).
3. On macOS, the index is restored with ``NoteIndexing/loadFromDisk()``. If its integrity checks fail, a full reindex is queued.
4. Notes are scheduled for (incremental) indexing, and directory and per-file watchers are started.

### Opening and editing a note

1. Selecting a row sets ``NoteStore/selectedNoteID``. Back and forward navigation history is kept as well (``NoteStore/navigateBack()``, ``NoteStore/navigateForward()``).
2. ``NoteEditorView`` loads the body in `.task(id:)` with ``NoteStore/loadFullNote(_:)``.
3. Each keystroke updates ``EditorViewModel``, which restarts a **1-second autosave debounce**.
4. When the debounce fires, the view model's save closure looks the note up fresh in ``NoteStore/notes`` by ID, so a rename that happened in the meantime is respected, and calls ``NoteStore/updateNote(_:)``.
5. `updateNote` writes the file through ``FileService``, refreshes the metadata, re-opens that file's watcher, and **schedules** re-indexing.

### Indexing is debounced separately (300 s)

Embedding is expensive, so ``NoteStore`` uses a per-note debounce (`indexDebounceDuration`, default 300 seconds, injectable for tests). Every further change to the same note restarts its timer. The paths that schedule indexing are `updateNote`, cold-start `load`, `renameNote` and `reloadExternalChanges`. Only `createNote` indexes immediately, and ``NoteStore/reindexAll()`` clears the index and enqueues everything at once.

The queue (`noteIndexQueue`) holds ``NoteMetadata``, not ``Note``. The worker reads each body from disk just before calling ``NoteIndexing/indexNoteIfChanged(_:)`` and discards it afterwards, so even a full reindex keeps only one body in memory.

### Renaming

``NoteStore/renameNote(_:to:onComplete:)`` renames the file, then rewrites `[[Old Name]]` wikilinks in every other note. It processes candidates **one file at a time** (load → rewrite → save) rather than holding all bodies in memory. The rename and every changed note are scheduled for reindexing.

### External changes

The MCP server, iCloud sync and other editors can change files behind the app's back. ``NoteStore`` watches:

- the **directory** (`.write`, `.link` events) for added and removed files, and
- **every file** (`.write`, `.extend`, `.rename`, `.delete`) for in-place edits, which the directory watcher cannot see.

Any event calls ``NoteStore/scheduleExternalReload()`` (1 s debounce) → ``NoteStore/reloadExternalChanges()``. The reload diffs fresh metadata against memory by `modifiedAt`, `filename`, `tags` and `isBookmarked` (no body reads), removes deleted notes from the index, and schedules indexing for added or changed ones.

> Important: Writing a file atomically replaces its inode, so the per-file watcher must be re-opened (`watchFiles([note])`) after **every** write the app makes. Forgetting this silently breaks external-change detection for that note.

### Searching

The sidebar's `.searchable` text is independent of ``SidebarMode``. When it is non-empty, ``SidebarView`` shows:

- **Title** results: filename substring match on metadata.
- **Content** results: ``NoteStore/searchNoteBodies(query:in:)``, debounced by 300 ms. It scans each candidate's body from disk one at a time, builds a ``SnippetBuilder/Match``, and discards the body. Tag matches are returned as well, without a snippet.
- **Related** results: semantic matches. These are currently not wired up; see <doc:KnownGapsAndDiscrepancies>.

### Lazy-loading rule

> Important: Never add code that keeps many full ``Note`` values in memory inside the app. Use ``NoteMetadata`` (which includes a ~400-character ``NoteMetadata/preview``) for lists, and load one body at a time with ``FileServicing/loadNote(at:)``. ``FileServicing/loadAllNotes()`` exists **only** for the App Intents, which run with their own ``FileService`` instance.

## Topics

### Key Types

- ``NoteStore``
- ``EditorViewModel``
- ``NoteMetadata``
- ``FileService``
