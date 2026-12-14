import Foundation

/// Lightweight, always-in-memory representation of a note — everything except `body`.
///
/// ``NoteStore/notes`` holds these for every note at all times; they drive the sidebar list,
/// tag lists, selection, and change detection for external edits. The full ``Note`` (with body)
/// is loaded from disk on demand (see ``NoteStore/loadFullNote(_:)``) and is expected to be
/// resident for at most one note at a time (the one open in the editor, or transiently while a
/// single note is being renamed/indexed/searched).
///
/// Produced by ``FileService/loadAllNotesMetadata()`` (which reads each file once and keeps only
/// a bounded ``preview``) or derived from an already-loaded note via ``init(_:previewLength:)``.
/// It's a `Sendable` value type, so it can be built off the main actor (``NoteStore/load()`` does
/// this inside `Task.detached`).
public struct NoteMetadata: Identifiable, Hashable, Sendable {
    /// Stable identity, mirrored from the frontmatter `uid` (same as ``Note/id``).
    public var id: UUID
    /// Display name without the `.md` extension (same as ``Note/filename``).
    public var filename: String
    /// Frontmatter tags (same as ``Note/tags``).
    public var tags: [String]
    /// Location of the `.md` file; changes on rename.
    public var fileURL: URL
    /// Frontmatter `bookmarked` flag (same as ``Note/isBookmarked``).
    public var isBookmarked: Bool
    /// File modification date. Used by ``NoteStore`` to detect external changes without
    /// reading bodies.
    public var modifiedAt: Date
    /// File creation date.
    public var createdAt: Date
    /// Stripped-markdown snippet of the first ~400 raw characters of body, computed once when
    /// the note is read. Powers the sidebar row preview without holding the full body.
    public var preview: String

    /// Memberwise initializer. Prefer ``init(_:previewLength:)`` when a full ``Note`` is at hand.
    public init(
        id: UUID,
        filename: String,
        tags: [String],
        fileURL: URL,
        isBookmarked: Bool,
        modifiedAt: Date,
        createdAt: Date,
        preview: String
    ) {
        self.id = id
        self.filename = filename
        self.tags = tags
        self.fileURL = fileURL
        self.isBookmarked = isBookmarked
        self.modifiedAt = modifiedAt
        self.createdAt = createdAt
        self.preview = preview
    }
}

extension NoteMetadata {
    /// Derives metadata from an already-loaded full `Note` — used right after create/update/
    /// rename so callers never need to re-read the file just to refresh the in-memory metadata.
    ///
    /// - Parameters:
    ///   - note: The fully loaded note; its body is only used to compute ``preview``.
    ///   - previewLength: Number of raw body characters fed into ``makePreview(from:maxLength:)``.
    public init(_ note: Note, previewLength: Int = 400) {
        self.init(
            id: note.id,
            filename: note.filename,
            tags: note.tags,
            fileURL: note.fileURL,
            isBookmarked: note.isBookmarked,
            modifiedAt: note.modifiedAt,
            createdAt: note.createdAt,
            preview: Self.makePreview(from: note.body, maxLength: previewLength)
        )
    }

    /// Builds the single-line sidebar preview for a note body.
    ///
    /// Takes the first `maxLength` raw characters (truncating *before* stripping keeps the cost
    /// bounded for huge notes), removes Markdown syntax via ``MarkdownPatterns/stripMarkdown(_:)``,
    /// trims each line, drops empty lines, and joins the rest with single spaces.
    ///
    /// - Parameters:
    ///   - body: Markdown body (without frontmatter).
    ///   - maxLength: Maximum number of raw body characters to consider.
    /// - Returns: A plain-text, single-line preview (possibly empty).
    public static func makePreview(from body: String, maxLength: Int = 400) -> String {
        MarkdownPatterns.stripMarkdown(String(body.prefix(maxLength)))
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
