import Foundation

/// A note as read from disk by the MCP server.
///
/// The server's private copy of the note model — distinct from the app's `Note` type, since
/// `mcpnotes-server` does not depend on `mcpnotes-app`. Always carries the full body. Produced by
/// ``NotesService`` from a `.md` file parsed with the server's own ``FrontmatterParser``.
struct Note: Sendable {
    /// The stable `uid` from the YAML frontmatter; the identifier MCP tools accept and return.
    var id: UUID
    /// The filename without the `.md` extension; doubles as the note's title and wikilink target.
    var filename: String
    /// Tags from the frontmatter `tags: [...]` list.
    var tags: [String]
    /// `true` if the frontmatter contains `bookmarked: true`.
    var isBookmarked: Bool
    /// The markdown body after the frontmatter block.
    var body: String
    /// Absolute file URL of the `.md` file.
    var fileURL: URL
}
