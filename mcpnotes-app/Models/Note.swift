import Foundation

/// A note stored as a Markdown file with YAML frontmatter, including its full body.
///
/// `Note` is the complete, on-disk representation of a single note: one flat `.md` file whose
/// mandatory frontmatter block carries `uid`, `tags` and (optionally) `bookmarked: true`,
/// followed by the Markdown body. ``FrontmatterParser`` converts between the file text and the
/// frontmatter fields; ``FileService`` performs all reads and writes.
///
/// Because a note's body can be large, `Note` values are **not** kept around for every note.
/// ``NoteStore`` holds only ``NoteMetadata`` for all notes and loads a full `Note` on demand via
/// ``NoteStore/loadFullNote(_:)`` — at most one full body is expected to be resident at a time
/// (the note open in the editor, or transiently inside a read-check-discard loop such as
/// indexing, rename cascades, or content search). The only exception is
/// ``FileService/loadAllNotes()``, used by the out-of-process App Intents.
///
/// The `mcpnotes-server` target keeps its own private copy of this type; keep the file format
/// in sync if you change it.
public struct Note: Identifiable, Hashable, Sendable {
    /// Stable identity of the note, persisted in the frontmatter `uid` field.
    ///
    /// Survives renames (unlike ``filename`` / ``fileURL``), so it's what selection, editor
    /// view identity, and the RAG index key on.
    public var id: UUID
    /// Display name — the file name without the `.md` extension.
    ///
    /// Must satisfy ``NoteFilenameValidator`` when changed through the UI. Also the target
    /// text of `[[wikilinks]]`, which is why renames cascade into other notes' bodies.
    public var filename: String
    /// Tags associated with the note, persisted as the frontmatter `tags: [...]` list.
    public var tags: [String]
    /// Markdown body content after the frontmatter block (frontmatter itself excluded).
    public var body: String
    /// Location of the note file on disk (`<notes directory>/<filename>.md`).
    public var fileURL: URL
    /// Whether this note is bookmarked (shown under ``SidebarMode/favorites``).
    ///
    /// Persisted as `bookmarked: true` in frontmatter; the key is omitted when `false`.
    public var isBookmarked: Bool
    /// Last modification date of the note file on disk (file-system attribute, not frontmatter).
    public var modifiedAt: Date
    /// Creation date of the note file on disk (file-system attribute, not frontmatter).
    public var createdAt: Date

    /// Creates an in-memory note. Does not touch the disk — use ``FileService`` to persist it.
    ///
    /// - Parameters:
    ///   - id: Frontmatter `uid`; a fresh UUID by default.
    ///   - filename: Name without the `.md` extension.
    ///   - tags: Frontmatter tags.
    ///   - body: Markdown body (without frontmatter).
    ///   - fileURL: Location of the `.md` file.
    ///   - isBookmarked: Frontmatter `bookmarked` flag.
    ///   - modifiedAt: File modification date.
    ///   - createdAt: File creation date.
    public init(
        id: UUID = UUID(),
        filename: String,
        tags: [String] = [],
        body: String = "",
        fileURL: URL,
        isBookmarked: Bool = false,
        modifiedAt: Date = .now,
        createdAt: Date = .now
    ) {
        self.id = id
        self.filename = filename
        self.tags = tags
        self.body = body
        self.fileURL = fileURL
        self.isBookmarked = isBookmarked
        self.modifiedAt = modifiedAt
        self.createdAt = createdAt
    }
}
