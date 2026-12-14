import Foundation

/// Abstraction over note disk I/O, so ``NoteStore`` can be tested without touching the disk.
///
/// ``FileService`` is the production conformance; tests use `MockFileService`
/// (in `NoteStoreTests.swift`). Implementations work on flat `.md` files with YAML frontmatter
/// (see ``FrontmatterParser``). The split between ``loadAllNotesMetadata()`` and
/// ``loadNote(at:)`` exists to support lazy body loading: callers should hold at most one full
/// note body at a time.
public protocol FileServicing {
    /// Loads every note with its full body. Used by `AppIntents/*` (their own `FileService`
    /// instance, outside `NoteStore`), which genuinely need every note's content at once.
    func loadAllNotes() async throws -> [Note]
    /// Loads metadata (no body) for every note — what `NoteStore.notes` stays populated with.
    func loadAllNotesMetadata() async throws -> [NoteMetadata]
    /// Loads a single note's full content on demand (e.g. when opening it in the editor).
    func loadNote(at fileURL: URL) async throws -> Note
    /// Writes a note (frontmatter + body) to its ``Note/fileURL``, replacing the file atomically.
    func saveNote(_ note: Note) throws
    /// Creates and writes a new empty note named `baseName`, uniquified with a numeric suffix
    /// if that name is taken.
    func createNote(baseName: String) throws -> Note
    /// Flips the `bookmarked` frontmatter flag without requiring the caller to hold the body.
    func setBookmarked(_ isBookmarked: Bool, at fileURL: URL) throws
    /// Removes the note's file (``FileService`` moves it to the Trash).
    func deleteNote(_ metadata: NoteMetadata) throws
    /// Renames the note's file to `<newName>.md` and returns the updated metadata. Does not
    /// rewrite wikilinks in other notes.
    func renameNote(_ metadata: NoteMetadata, to newName: String) throws -> NoteMetadata
}
