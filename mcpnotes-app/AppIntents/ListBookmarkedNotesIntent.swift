import AppIntents
import Foundation

/// Lets Siri/Shortcuts list bookmarked notes without opening the app.
///
/// Reads every note via its own ``FileService`` (``FileService/loadAllNotes()``), independent of
/// ``NoteStore``. Available on macOS and iOS.
struct ListBookmarkedNotesIntent: AppIntent {
    /// Action name shown in Shortcuts.
    static var title: LocalizedStringResource = "List Bookmarked Notes"
    /// Action description shown in Shortcuts.
    static var description = IntentDescription("Lists bookmarked notes in MCP Notes.")

    /// Returns all notes with `bookmarked: true`, sorted by filename, and a dialog listing their titles.
    ///
    /// - Throws: File I/O errors from ``FileService``.
    func perform() async throws -> some IntentResult & ReturnsValue<[NoteEntity]> & ProvidesDialog {
        let notes = try await FileService().loadAllNotes()
        let bookmarked = notes
            .filter(\.isBookmarked)
            .sorted { $0.filename.localizedCompare($1.filename) == .orderedAscending }
            .map(NoteEntity.init(note:))

        guard !bookmarked.isEmpty else {
            return .result(value: [], dialog: IntentDialog("No bookmarked notes."))
        }

        let titles = bookmarked.map(\.title).joined(separator: ", ")
        let dialog = bookmarked.count == 1
            ? IntentDialog("1 bookmarked note: \(titles).")
            : IntentDialog("\(bookmarked.count) bookmarked notes: \(titles).")
        return .result(value: bookmarked, dialog: dialog)
    }
}
