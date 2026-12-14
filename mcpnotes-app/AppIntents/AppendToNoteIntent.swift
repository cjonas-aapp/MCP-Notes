import AppIntents
import Foundation

/// Lets Siri/Shortcuts add text to an existing note without opening the app — "add to my note
/// X: buy milk". Appends rather than replacing `body`, unlike `mcpnotes-server`'s `update_note`
/// tool (which overwrites the whole body); a voice command should never risk wiping a note.
///
/// Like all intents in this folder it runs independently of ``NoteStore`` (possibly in a
/// background process instance before the store has loaded): it creates its own ``FileService``
/// and loads every note's full body with ``FileService/loadAllNotes()``. The write is picked up
/// by ``NoteStore``'s file watchers if the app is running. Available on macOS and iOS.
struct AppendToNoteIntent: AppIntent {
    /// Action name shown in Shortcuts.
    static var title: LocalizedStringResource = "Add to Note"
    /// Action description shown in Shortcuts.
    static var description = IntentDescription("Appends text to the end of an existing note in MCP Notes.")

    /// The note to append to, resolved via ``NoteEntityQuery``.
    @Parameter(title: "Note")
    var target: NoteEntity

    /// The text to append.
    @Parameter(title: "Text")
    var text: String

    /// "Add <text> to <note>" sentence shown in the Shortcuts editor.
    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$text) to \(\.$target)")
    }

    /// Appends ``text`` to the note's body and saves it.
    ///
    /// An empty body is replaced by the text; otherwise the text is separated from the existing body
    /// by a blank line (or one newline if the body already ends with `\n`).
    ///
    /// - Returns: The updated note as a ``NoteEntity`` plus a confirmation dialog.
    /// - Throws: `AppIntentError.Unrecoverable.entityNotFound` if the note no longer exists, or
    ///   file I/O errors from ``FileService``.
    func perform() async throws -> some IntentResult & ReturnsValue<NoteEntity> & ProvidesDialog {
        let fileService = FileService()
        let notes = try await fileService.loadAllNotes()
        guard var note = notes.first(where: { $0.id == target.id }) else {
            throw AppIntentError.Unrecoverable.entityNotFound
        }

        if note.body.isEmpty {
            note.body = text
        } else {
            note.body += note.body.hasSuffix("\n") ? "\n\(text)" : "\n\n\(text)"
        }
        try fileService.saveNote(note)

        return .result(value: NoteEntity(note: note), dialog: "Added to \u{201C}\(note.filename)\u{201D}.")
    }
}
