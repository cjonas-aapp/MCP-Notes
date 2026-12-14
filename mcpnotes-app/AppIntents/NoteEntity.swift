import AppIntents
import Foundation

/// Represents a note to Siri, Spotlight, and the Shortcuts app.
///
/// Identified by the note's `uid` frontmatter field (``Note/id``), so an entity handed back by
/// Siri stays valid across renames. A lightweight snapshot: it holds only the title and a short
/// snippet, never the full body. Resolved by ``NoteEntityQuery``.
struct NoteEntity: AppEntity {
    /// The note's `uid`; stable across launches, devices and renames.
    let id: UUID
    /// The note's filename (without `.md`).
    let title: String
    /// The first 80 characters of the markdown-stripped body, shown as subtitle.
    let snippet: String

    /// Type name shown by the system ("Note").
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Note"
    /// The query the system uses to resolve and suggest notes.
    static var defaultQuery = NoteEntityQuery()

    /// Title plus snippet subtitle.
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(snippet)")
    }

    /// Snapshots a fully loaded note.
    ///
    /// - Parameter note: A note with its body loaded (used to build ``snippet``).
    init(note: Note) {
        id = note.id
        title = note.filename
        let stripped = MarkdownPatterns.stripMarkdown(note.body)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        snippet = String(stripped.prefix(80))
    }
}

/// Looks up notes for Siri/Shortcuts by reading directly from disk via ``FileService``, the same
/// way the MCP server (a separate process with no access to ``NoteStore``'s in-memory state) reads
/// notes — an App Intent can run in the background before ``NoteStore/load()`` has populated anything.
///
/// Every method calls ``FileService/loadAllNotes()``, loading all full bodies.
struct NoteEntityQuery: EntityQuery, EntityStringQuery {
    /// Resolves entities by `uid`; unknown identifiers are omitted.
    ///
    /// - Throws: File I/O errors.
    func entities(for identifiers: [NoteEntity.ID]) async throws -> [NoteEntity] {
        let notes = try await FileService().loadAllNotes()
        return notes
            .filter { identifiers.contains($0.id) }
            .map(NoteEntity.init(note:))
    }

    /// The 10 most recently modified notes, offered as suggestions in parameter pickers.
    ///
    /// - Throws: File I/O errors.
    func suggestedEntities() async throws -> [NoteEntity] {
        let notes = try await FileService().loadAllNotes()
        return notes
            .sorted { $0.modifiedAt > $1.modifiedAt }
            .prefix(10)
            .map(NoteEntity.init(note:))
    }

    /// Title-only match, mirroring `mcpnotes-server`'s `find_note` tool — lets Siri/Shortcuts
    /// resolve the `target` parameter of ``OpenNoteIntent`` (and the other note-taking intents) by
    /// the name the user types or speaks.
    ///
    /// - Parameter string: Case-insensitive substring to look for in filenames.
    /// - Returns: Matching notes sorted by filename.
    /// - Throws: File I/O errors.
    func entities(matching string: String) async throws -> [NoteEntity] {
        let lowercased = string.lowercased()
        let notes = try await FileService().loadAllNotes()
        return notes
            .filter { $0.filename.lowercased().contains(lowercased) }
            .sorted { $0.filename.localizedCompare($1.filename) == .orderedAscending }
            .map(NoteEntity.init(note:))
    }
}
