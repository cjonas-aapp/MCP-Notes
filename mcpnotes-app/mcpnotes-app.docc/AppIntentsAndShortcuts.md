# App Intents and Shortcuts

How notes are exposed to Shortcuts, Siri and Spotlight.

## Overview

The App Intents in `AppIntents/` run **outside** the normal UI flow, often in a separate process. They do not use ``NoteStore``: each intent creates its own ``FileService`` and, when it needs to search, reads every note with ``FileServicing/loadAllNotes()``. This is the only sanctioned use of that full-body API (see <doc:NoteLifecycleAndDataFlow>).

| Intent | Purpose |
| --- | --- |
| ``CreateNoteIntent`` | Create a note with a validated title (``NoteFilenameValidator``) and an optional body. |
| ``AppendToNoteIntent`` | Append text to an existing note. |
| ``OpenNoteIntent`` | Bring the app forward and select a note. |
| ``SearchNotesIntent`` | Case-insensitive substring search over title, body and tags (up to 10 results). |
| ``ListBookmarkedNotesIntent`` | List bookmarked notes. |
| ``ToggleBookmarkIntent`` | Flip a note's `bookmarked` frontmatter flag. |

``NoteEntity`` with ``NoteEntityQuery`` represents a note to the system. Its identifier is the note's frontmatter `uid`, which stays stable across renames. ``MCPNotesShortcuts`` registers the App Shortcuts phrases, which are localized in `AppShortcuts.xcstrings`.

### Opening a note from an intent

An intent cannot reach the running UI directly. ``OpenNoteIntent`` stores the target ID in ``PendingNoteNavigation``; when the scene becomes active, ``MCPNotesApp`` calls ``PendingNoteNavigation/consume()`` and assigns the result to ``NoteStore/selectedNoteID``. The same scene-phase handler also calls ``NoteStore/scheduleExternalReload()`` to pick up changes made while the app was in the background.

## Topics

### Intents

- ``CreateNoteIntent``
- ``AppendToNoteIntent``
- ``OpenNoteIntent``
- ``SearchNotesIntent``
- ``ListBookmarkedNotesIntent``
- ``ToggleBookmarkIntent``

### Entities and Shortcuts

- ``NoteEntity``
- ``NoteEntityQuery``
- ``MCPNotesShortcuts``
- ``PendingNoteNavigation``
