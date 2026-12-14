import AppIntents
import Foundation

/// Lets Siri/Shortcuts open a specific note by name.
///
/// Brings the app to the foreground (`openAppWhenRun`) and hands the target off via
/// ``PendingNoteNavigation`` rather than mutating ``NoteStore`` directly, since this intent may
/// run in a different process instance than the one that becomes visible to the user. The app
/// consumes the request on its next foreground transition. Available on macOS and iOS.
struct OpenNoteIntent: AppIntent {
    /// Action name shown in Shortcuts.
    static var title: LocalizedStringResource = "Open Note"
    /// Action description shown in Shortcuts.
    static var description = IntentDescription("Opens a note in MCP Notes.")
    /// Launches/foregrounds the app when the intent runs.
    static var openAppWhenRun: Bool = true

    /// The note to open, resolved via ``NoteEntityQuery``.
    @Parameter(title: "Note")
    var target: NoteEntity

    /// "Open <note>" sentence shown in the Shortcuts editor.
    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$target)")
    }

    /// Verifies the note still exists on disk and records it as the pending navigation target.
    ///
    /// - Throws: `AppIntentError.Unrecoverable.entityNotFound` if the note no longer exists, or
    ///   file I/O errors from ``FileService``.
    func perform() async throws -> some IntentResult {
        let notes = try await FileService().loadAllNotes()
        guard notes.contains(where: { $0.id == target.id }) else {
            throw AppIntentError.Unrecoverable.entityNotFound
        }
        PendingNoteNavigation.request(target.id)
        return .result()
    }
}
