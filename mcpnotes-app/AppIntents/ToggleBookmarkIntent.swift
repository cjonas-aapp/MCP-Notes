import AppIntents
import Foundation

/// Lets Siri/Shortcuts bookmark or unbookmark a note by name without opening the app.
///
/// Uses its own ``FileService`` (``FileService/loadAllNotes()`` then
/// ``FileService/saveNote(_:)``), independent of ``NoteStore``; the running app picks up the
/// change through its file watchers. Available on macOS and iOS.
struct ToggleBookmarkIntent: AppIntent {
    /// Action name shown in Shortcuts.
    static var title: LocalizedStringResource = "Toggle Note Bookmark"
    /// Action description shown in Shortcuts.
    static var description = IntentDescription("Adds or removes a note from Bookmarks in MCP Notes.")

    /// The note whose bookmark flag is flipped, resolved via ``NoteEntityQuery``.
    @Parameter(title: "Note")
    var target: NoteEntity

    /// "Toggle bookmark for <note>" sentence shown in the Shortcuts editor.
    static var parameterSummary: some ParameterSummary {
        Summary("Toggle bookmark for \(\.$target)")
    }

    /// Flips the note's `bookmarked` frontmatter flag and saves the note.
    ///
    /// - Returns: The updated note as a ``NoteEntity`` plus a dialog stating the new state.
    /// - Throws: `AppIntentError.Unrecoverable.entityNotFound` if the note no longer exists, or
    ///   file I/O errors from ``FileService``.
    func perform() async throws -> some IntentResult & ReturnsValue<NoteEntity> & ProvidesDialog {
        let fileService = FileService()
        let notes = try await fileService.loadAllNotes()
        guard var note = notes.first(where: { $0.id == target.id }) else {
            throw AppIntentError.Unrecoverable.entityNotFound
        }

        note.isBookmarked.toggle()
        try fileService.saveNote(note)

        let dialog: IntentDialog = note.isBookmarked
            ? IntentDialog("Bookmarked \u{201C}\(note.filename)\u{201D}.")
            : IntentDialog("Removed \u{201C}\(note.filename)\u{201D} from bookmarks.")
        return .result(value: NoteEntity(note: note), dialog: dialog)
    }
}
