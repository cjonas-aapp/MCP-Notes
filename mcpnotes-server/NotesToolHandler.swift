import Foundation
import MCP
import ImageIO
import UniformTypeIdentifiers

/// Defines and implements the MCP tools exposed by `mcpnotes-server`.
///
/// A caseless namespace. ``tools`` is returned for `tools/list`; ``call(_:service:searcher:)``
/// dispatches `tools/call`. Handlers are stateless: file-based tools read notes fresh from disk
/// through ``NotesService``, index-based tools query the app-built RAG index through
/// ``RAGSearching``.
///
/// ## Conventions
/// - Notes are identified by their frontmatter `uid` (a UUID string). List-style results are
///   plain text, one note per line, formatted `uid:<UUID>  <filename>` (two spaces), sorted by
///   filename unless noted otherwise.
/// - Argument and lookup failures are returned as a text result with `isError: true` (not as a
///   protocol error). An empty result set is a normal (non-error) text message such as
///   `"No notes found."`.
/// - Writes (`update_note`, `create_note`) go straight to the `.md` files; the running app
///   detects them via its file watchers and re-indexes, so index-based tools may lag behind until
///   the app has re-indexed (the app debounces indexing).
///
/// ## Tools
/// - `list_notes` — no arguments. Every note, `uid:<UUID>  <filename>` per line. Empty vault:
///   `"No notes found."`.
/// - `list_notes_by_tag` — `tag` (string, required, exact case-sensitive match). Notes with that
///   tag, same line format. Uses the RAG index's tag table when the index is ready, otherwise
///   scans files. Errors: missing `tag`.
/// - `list_tags` — no arguments. Every tag with its note count, `<tag> (<count>)` per line,
///   sorted by tag. Index-backed when ready, otherwise scans files. Empty: `"No tags found."`.
/// - `find_note` — `title` (string, required). Case-insensitive substring match on the filename.
///   Same line format. Errors: missing `title`.
/// - `search_notes` — `query` (string, required), `limit` (integer, default 10).
///   Case-insensitive substring match against filename, body, or any tag. Lines are
///   `uid:<UUID>  <filename> [tags: a, b]` (tag suffix only if tagged), sorted by filename and
///   truncated to `limit`. Errors: missing `query`.
/// - `get_note` — `uid` (string, required). Returns a text block
///   `# <filename>\nuid: <UUID>\ntags: a, b` (or `tags: (none)`), a blank line, then the raw
///   markdown body (frontmatter not included). Images embedded as `![[file.png]]` that exist in
///   the notes directory are appended as image content blocks (see
///   ``imageAttachments(in:service:)``). Errors: missing/invalid `uid`, note not found.
/// - `update_note` — `uid` (string, required), `body` (string, required). Replaces the whole
///   body; `uid`, tags and bookmark flag are preserved. Returns `"Note updated successfully."`.
///   Errors: missing/invalid `uid`, missing `body`, note not found, write failure.
/// - `create_note` — `title` (string, required, non-empty; used as filename), `tags` (array of
///   strings, optional), `body` (string, optional). A numeric suffix is added if the filename is
///   taken. Returns `"Created note '<filename>' with uid:<UUID>"`. Errors: missing/empty `title`,
///   write failure.
/// - `rag_search` — `query` (string, required), `limit` (integer, default 5). Hybrid search:
///   vector similarity (multilingual-e5-small, query embedded via the embeddings XPC service)
///   fused with FTS5 BM25 by reciprocal rank fusion. Lines are
///   `v:<vectorRank> h:<bm25Rank or ->  score:<cosine, 3 decimals>  uid:<UUID>  <filename>  [tags: …]`,
///   ordered by fused score. Errors: missing `query`; `isError` result if the index is not ready
///   (RAG disabled in the app or not yet built). Embedding failures are thrown and surface as an
///   MCP protocol error.
/// - `get_note_links` — `uid` (string, required). Resolved `[[wikilinks]]` from the RAG index, as
///   two sections `outgoing (this note links to):` and `incoming (notes linking to this note):`,
///   each listing indented `uid:<UUID>  <filename>` lines or `(none)`. Returns empty sections if
///   the index is unavailable. Errors: missing/invalid `uid`.
///
/// **macOS-only** (part of the `mcpnotes-server` target).
enum NotesToolHandler {

    // MARK: - Tool definitions

    /// The tool definitions (name, description, JSON input schema, annotations) advertised to MCP
    /// clients via `tools/list`. Descriptions here are what the client's model sees; keep them in
    /// sync with the behavior documented on ``NotesToolHandler``.
    static let tools: [Tool] = [
        Tool(
            name: "list_tags",
            description: "List all tags used across all notes, with the count of notes per tag.",
            inputSchema: ["type": "object", "properties": [:]],
            annotations: Tool.Annotations(readOnlyHint: true, openWorldHint: false)
        ),
        Tool(
            name: "list_notes_by_tag",
            description: "List all notes that have a specific tag.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "tag": ["type": "string", "description": "Tag name (exact match)"]
                ],
                "required": ["tag"]
            ],
            annotations: Tool.Annotations(readOnlyHint: true, openWorldHint: false)
        ),
        Tool(
            name: "list_notes",
            description: "List all notes. Returns filename and uid for every note.",
            inputSchema: [
                "type": "object",
                "properties": [:]
            ],
            annotations: Tool.Annotations(readOnlyHint: true, openWorldHint: false)
        ),
        Tool(
            name: "search_notes",
            description: "Search notes by keyword in filename, body, and tags. Returns matching notes sorted by filename.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "query": [
                        "type": "string",
                        "description": "Keyword to search for (case-insensitive)"
                    ],
                    "limit": [
                        "type": "integer",
                        "description": "Maximum number of results to return (default 10)"
                    ]
                ],
                "required": ["query"]
            ],
            annotations: Tool.Annotations(readOnlyHint: true, openWorldHint: false)
        ),
        Tool(
            name: "get_note",
            description: "Get the full content of a note by its UID. Any images embedded in the note (![[image.png]]) are returned alongside the text as separate image content blocks; large images are automatically downscaled and re-encoded as JPEG to stay within tool result size limits.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "uid": [
                        "type": "string",
                        "description": "Note UID (UUID string from search_notes results)"
                    ]
                ],
                "required": ["uid"]
            ],
            annotations: Tool.Annotations(readOnlyHint: true, openWorldHint: false)
        ),
        Tool(
            name: "update_note",
            description: "Replace the markdown body of a note. Frontmatter (uid, tags) is preserved.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "uid": [
                        "type": "string",
                        "description": "Note UID (UUID string)"
                    ],
                    "body": [
                        "type": "string",
                        "description": "New markdown body content"
                    ]
                ],
                "required": ["uid", "body"]
            ],
            annotations: Tool.Annotations(destructiveHint: true, idempotentHint: true, openWorldHint: false)
        ),
        Tool(
            name: "create_note",
            description: "Create a new note with the given title, optional tags, and optional body. Returns the uid of the created note.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "title": [
                        "type": "string",
                        "description": "Note title (used as filename)"
                    ],
                    "tags": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "Optional list of tags to assign to the note"
                    ],
                    "body": [
                        "type": "string",
                        "description": "Optional initial markdown body content"
                    ]
                ],
                "required": ["title"]
            ],
            annotations: Tool.Annotations(openWorldHint: false)
        ),
        Tool(
            name: "find_note",
            description: "Find notes by filename (title). Returns uid and filename for all matches.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "title": [
                        "type": "string",
                        "description": "Filename to search for (case-insensitive substring match)"
                    ]
                ],
                "required": ["title"]
            ],
            annotations: Tool.Annotations(readOnlyHint: true, openWorldHint: false)
        ),
        Tool(
            name: "get_note_links",
            description: "Get the outgoing wikilinks (notes this note links to) and incoming backlinks (notes that link to this note) for a given note UID.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "uid": [
                        "type": "string",
                        "description": "Note UID (UUID string)"
                    ]
                ],
                "required": ["uid"]
            ],
            annotations: Tool.Annotations(readOnlyHint: true, openWorldHint: false)
        ),
        Tool(
            name: "rag_search",
            description: "Hybrid BM25+vector semantic search (evaluation mode). Results show vector rank (v:N) and BM25 rank (h:N) for comparison. Sorted by combined hybrid score.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "query": [
                        "type": "string",
                        "description": "Natural-language query to search for semantically similar notes"
                    ],
                    "limit": [
                        "type": "integer",
                        "description": "Maximum number of results to return (default 5)"
                    ]
                ],
                "required": ["query"]
            ],
            annotations: Tool.Annotations(readOnlyHint: true, openWorldHint: false)
        )
    ]

    // MARK: - Dispatch

    /// Dispatches a `tools/call` request to the matching tool implementation.
    ///
    /// - Parameters:
    ///   - params: The tool name and its JSON arguments (missing arguments are treated as `{}`).
    ///   - service: File access to the notes directory.
    ///   - searcher: Access to the app-built RAG index (vectors, FTS, tags, links).
    /// - Returns: The tool result; validation and lookup failures are results with `isError: true`.
    /// - Throws: `MCPError.methodNotFound` for an unknown tool name, or embedding errors from `rag_search`.
    static func call(_ params: CallTool.Parameters, service: NotesService, searcher: any RAGSearching) async throws -> CallTool.Result {
        switch params.name {
        case "list_tags":
            return await listTags(service: service, searcher: searcher)
        case "list_notes_by_tag":
            return await listNotesByTag(params.arguments ?? [:], service: service, searcher: searcher)
        case "list_notes":
            return listNotes(service: service)
        case "search_notes":
            return searchNotes(params.arguments ?? [:], service: service)
        case "get_note":
            return getNote(params.arguments ?? [:], service: service)
        case "update_note":
            return updateNote(params.arguments ?? [:], service: service)
        case "create_note":
            return createNote(params.arguments ?? [:], service: service)
        case "find_note":
            return findNote(params.arguments ?? [:], service: service)
        case "get_note_links":
            return await getNoteLinks(params.arguments ?? [:], searcher: searcher)
        case "rag_search":
            return try await ragSearch(params.arguments ?? [:], service: service, searcher: searcher)
        default:
            throw MCPError.methodNotFound("Unknown tool: \(params.name)")
        }
    }

    // MARK: - Tool implementations

    /// `list_tags`: tag counts from the index when ready, otherwise computed from all note files.
    private static func listTags(service: NotesService, searcher: any RAGSearching) async -> CallTool.Result {
        if await searcher.isReady {
            let tags = await searcher.allTags()
            guard !tags.isEmpty else { return text("No tags found.") }
            let lines = tags.map { "\($0.tag) (\($0.count))" }
            return text(lines.joined(separator: "\n"))
        }
        let notes = service.loadAll()
        var counts: [String: Int] = [:]
        for note in notes {
            for tag in note.tags { counts[tag, default: 0] += 1 }
        }
        guard !counts.isEmpty else { return text("No tags found.") }
        let lines = counts.sorted { $0.key < $1.key }
            .map { "\($0.key) (\($0.value))" }
        return text(lines.joined(separator: "\n"))
    }

    /// `list_notes_by_tag`: notes carrying an exact tag, from the index when ready, otherwise from files.
    private static func listNotesByTag(_ args: [String: Value], service: NotesService, searcher: any RAGSearching) async -> CallTool.Result {
        guard let tag = args["tag"]?.stringValue else {
            return error("Missing required argument: tag")
        }
        if await searcher.isReady {
            let matches = await searcher.notes(forTag: tag)
            guard !matches.isEmpty else { return text("No notes found with tag '\(tag)'.") }
            let lines = matches.map { "uid:\($0.uuid.uuidString)  \($0.filename)" }
            return text(lines.joined(separator: "\n"))
        }
        let matches = service.loadAll()
            .filter { $0.tags.contains(tag) }
            .sorted { $0.filename.localizedCompare($1.filename) == .orderedAscending }
        guard !matches.isEmpty else { return text("No notes found with tag '\(tag)'.") }
        let lines = matches.map { "uid:\($0.id.uuidString)  \($0.filename)" }
        return text(lines.joined(separator: "\n"))
    }

    /// `list_notes`: every note, sorted by filename.
    private static func listNotes(service: NotesService) -> CallTool.Result {
        let notes = service.loadAll()
            .sorted { $0.filename.localizedCompare($1.filename) == .orderedAscending }
        guard !notes.isEmpty else {
            return text("No notes found.")
        }
        let lines = notes.map { "uid:\($0.id.uuidString)  \($0.filename)" }
        return text(lines.joined(separator: "\n"))
    }

    /// `search_notes`: case-insensitive substring search over filename, body and tags.
    private static func searchNotes(_ args: [String: Value], service: NotesService) -> CallTool.Result {
        guard let query = args["query"]?.stringValue else {
            return error("Missing required argument: query")
        }
        let limit = args["limit"].flatMap { Int($0) } ?? 10
        let lowercased = query.lowercased()

        let matches = service.loadAll()
            .filter { note in
                note.filename.lowercased().contains(lowercased)
                    || note.body.lowercased().contains(lowercased)
                    || note.tags.contains { $0.lowercased().contains(lowercased) }
            }
            .sorted { $0.filename.localizedCompare($1.filename) == .orderedAscending }
            .prefix(limit)

        guard !matches.isEmpty else {
            return text("No notes found matching '\(query)'.")
        }

        let lines = matches.map { note -> String in
            let tags = note.tags.isEmpty ? "" : " [tags: \(note.tags.joined(separator: ", "))]"
            return "uid:\(note.id.uuidString)  \(note.filename)\(tags)"
        }
        return text(lines.joined(separator: "\n"))
    }

    /// `get_note`: header + raw body text block, followed by embedded image attachments.
    private static func getNote(_ args: [String: Value], service: NotesService) -> CallTool.Result {
        guard
            let uidString = args["uid"]?.stringValue,
            let uid = UUID(uuidString: uidString)
        else {
            return error("Missing or invalid argument: uid")
        }
        guard let note = service.note(uid: uid) else {
            return error("Note not found: \(args["uid"]?.stringValue ?? "(nil)")")
        }
        let tagLine = note.tags.isEmpty ? "tags: (none)" : "tags: \(note.tags.joined(separator: ", "))"
        let output = """
        # \(note.filename)
        uid: \(note.id.uuidString)
        \(tagLine)

        \(note.body)
        """
        var content: [Tool.Content] = [.text(text: output, annotations: nil, _meta: nil)]
        content.append(contentsOf: imageAttachments(in: note.body, service: service))
        return CallTool.Result(content: content)
    }

    /// `update_note`: replaces a note's body via ``NotesService/updateNote(uid:body:)``.
    private static func updateNote(_ args: [String: Value], service: NotesService) -> CallTool.Result {
        guard
            let uidString = args["uid"]?.stringValue,
            let uid = UUID(uuidString: uidString)
        else {
            return error("Missing or invalid argument: uid")
        }
        guard let body = args["body"]?.stringValue else {
            return error("Missing required argument: body")
        }
        do {
            try service.updateNote(uid: uid, body: body)
            return text("Note updated successfully.")
        } catch {
            return Self.error("Failed to update note: \(error)")
        }
    }

    /// `create_note`: creates a new note file via ``NotesService/createNote(title:tags:body:)``.
    private static func createNote(_ args: [String: Value], service: NotesService) -> CallTool.Result {
        guard let title = args["title"]?.stringValue, !title.isEmpty else {
            return error("Missing or empty required argument: title")
        }
        let tags = args["tags"]?.arrayValue?.compactMap { $0.stringValue } ?? []
        let body = args["body"]?.stringValue ?? ""
        do {
            let note = try service.createNote(title: title, tags: tags, body: body)
            return text("Created note '\(note.filename)' with uid:\(note.id.uuidString)")
        } catch {
            return Self.error("Failed to create note: \(error)")
        }
    }

    /// `find_note`: case-insensitive substring match on filenames.
    private static func findNote(_ args: [String: Value], service: NotesService) -> CallTool.Result {
        guard let title = args["title"]?.stringValue else {
            return error("Missing required argument: title")
        }
        let lowercased = title.lowercased()
        let matches = service.loadAll()
            .filter { $0.filename.lowercased().contains(lowercased) }
            .sorted { $0.filename.localizedCompare($1.filename) == .orderedAscending }
        guard !matches.isEmpty else {
            return text("No notes found with title matching '\(title)'.")
        }
        let lines = matches.map { "uid:\($0.id.uuidString)  \($0.filename)" }
        return text(lines.joined(separator: "\n"))
    }

    /// `get_note_links`: outgoing wikilinks and backlinks for a note, read from the index's link table.
    private static func getNoteLinks(_ args: [String: Value], searcher: any RAGSearching) async -> CallTool.Result {
        guard let uidString = args["uid"]?.stringValue,
              let uid = UUID(uuidString: uidString) else {
            return error("Missing or invalid argument: uid")
        }
        let outgoing = await searcher.outgoingLinks(from: uid)
        let incoming = await searcher.incomingLinks(to: uid)
        let outLines = outgoing.isEmpty
            ? "  (none)"
            : outgoing.map { "  uid:\($0.uuid.uuidString)  \($0.filename)" }.joined(separator: "\n")
        let inLines = incoming.isEmpty
            ? "  (none)"
            : incoming.map { "  uid:\($0.uuid.uuidString)  \($0.filename)" }.joined(separator: "\n")
        return text("""
        outgoing (this note links to):
        \(outLines)

        incoming (notes linking to this note):
        \(inLines)
        """)
    }

    /// `rag_search`: hybrid vector + BM25 search; hits whose note file no longer exists are dropped.
    ///
    /// - Throws: Embedding errors from ``RAGSearching/searchRankedHybrid(query:limit:)``.
    private static func ragSearch(_ args: [String: Value], service: NotesService, searcher: any RAGSearching) async throws -> CallTool.Result {
        guard let query = args["query"]?.stringValue else {
            return error("Missing required argument: query")
        }
        guard await searcher.isReady else {
            return error("RAG index is not available. Enable RAG in the app and wait for indexing to complete.")
        }
        let limit = args["limit"].flatMap { Int($0) } ?? 5
        let ranked = try await searcher.searchRankedHybrid(query: query, limit: limit)
        guard !ranked.isEmpty else {
            return text("No semantically similar notes found for '\(query)'.")
        }
        let allNotes = service.loadAll()
        let noteMap = Dictionary(uniqueKeysWithValues: allNotes.map { ($0.id, $0) })
        let lines = ranked.compactMap { hit -> String? in
            guard let note = noteMap[hit.uuid] else { return nil }
            let score = String(format: "%.3f", hit.vectorScore)
            let hRank = hit.bm25Rank.map { "h:\($0)" } ?? "h:-"
            let tags = note.tags.isEmpty ? "" : "  [tags: \(note.tags.joined(separator: ", "))]"
            return "v:\(hit.vectorRank) \(hRank)  score:\(score)  uid:\(note.id.uuidString)  \(note.filename)\(tags)"
        }
        guard !lines.isEmpty else {
            return text("No notes found matching RAG results.")
        }
        return text(lines.joined(separator: "\n"))
    }

    // MARK: - Helpers

    /// Wraps `message` in a successful single-text-block result.
    private static func text(_ message: String) -> CallTool.Result {
        CallTool.Result(content: [.text(text: message, annotations: nil, _meta: nil)])
    }

    /// Wraps `message` in a single-text-block result with `isError: true`.
    private static func error(_ message: String) -> CallTool.Result {
        CallTool.Result(
            content: [.text(text: message, annotations: nil, _meta: nil)],
            isError: true
        )
    }

    // MARK: - Embedded images

    /// Matches the `![[Pasted image ...png]]` wikilink syntax the app inserts on image paste
    /// (png, jpg, jpeg, gif, webp, tiff, bmp; case-insensitive). Capture group 1 is the filename,
    /// resolved relative to the notes directory.
    private static let imageWikilinkRegex = try! NSRegularExpression(
        pattern: #"!\[\[([^\]\n]+\.(?:png|jpg|jpeg|gif|webp|tiff|bmp))\]\]"#,
        options: .caseInsensitive
    )

    /// Keeps a single oversized source file from being read into memory at all (10 MB).
    private static let maxSourceFileBytes = 10 * 1024 * 1024

    /// Files at or below this size are attached as-is (original format preserved).
    private static let downscaleThresholdBytes = 650_000

    /// MCP clients (e.g. Claude Desktop) reject tool results above ~1MB; leave headroom
    /// for the text block and JSON/base64 overhead by capping the combined image payload.
    private static let maxTotalImageBase64Bytes = 850_000

    /// Longest-edge pixel sizes tried, largest first, when an image must be downscaled.
    private static let thumbnailMaxDimensions: [CGFloat] = [1568, 1200, 900, 600, 400]
    /// JPEG qualities tried for each thumbnail size, highest first.
    private static let jpegQualities: [CGFloat] = [0.7, 0.5, 0.35, 0.2]

    /// Builds image content blocks for the `![[image]]` embeds in a note body.
    ///
    /// Each distinct filename is attached once, in order of appearance, while the shared base64
    /// budget (``maxTotalImageBase64Bytes``) lasts. Missing, unreadable, oversized or undecodable
    /// files are skipped silently.
    ///
    /// - Parameters:
    ///   - body: The raw markdown body.
    ///   - service: Provides the notes directory that image filenames are resolved against.
    /// - Returns: Base64 image content blocks (possibly empty).
    private static func imageAttachments(in body: String, service: NotesService) -> [Tool.Content] {
        let nsBody = body as NSString
        let matches = imageWikilinkRegex.matches(in: body, range: NSRange(location: 0, length: nsBody.length))
        var seenFilenames = Set<String>()
        var attachments: [Tool.Content] = []
        var remainingBudget = maxTotalImageBase64Bytes
        for match in matches {
            guard match.numberOfRanges > 1 else { continue }
            let filename = nsBody.substring(with: match.range(at: 1))
            guard seenFilenames.insert(filename).inserted else { continue }
            let url = service.directory.appendingPathComponent(filename)
            guard
                let rawData = try? Data(contentsOf: url),
                rawData.count <= maxSourceFileBytes,
                let payload = attachmentPayload(for: rawData, fileExtension: url.pathExtension, budget: remainingBudget)
            else { continue }
            remainingBudget -= payload.base64.utf8.count
            attachments.append(.image(data: payload.base64, mimeType: payload.mimeType, annotations: nil, _meta: nil))
            if remainingBudget <= 0 { break }
        }
        return attachments
    }

    /// Returns base64 image data guaranteed to fit within `budget` UTF-8 bytes, downscaling
    /// and re-encoding as JPEG as needed. Returns nil if it couldn't be brought under budget.
    ///
    /// Small files (≤ ``downscaleThresholdBytes``) keep their original format if they fit;
    /// otherwise every combination of ``thumbnailMaxDimensions`` × ``jpegQualities`` is tried in
    /// order until one fits.
    private static func attachmentPayload(for rawData: Data, fileExtension: String, budget: Int) -> (base64: String, mimeType: String)? {
        guard budget > 0 else { return nil }
        if rawData.count <= downscaleThresholdBytes {
            let base64 = rawData.base64EncodedString()
            if base64.utf8.count <= budget {
                return (base64, imageMimeType(forExtension: fileExtension))
            }
        }
        for maxDimension in thumbnailMaxDimensions {
            for quality in jpegQualities {
                guard let jpegData = downscaledJPEGData(from: rawData, maxDimension: maxDimension, quality: quality) else { continue }
                let base64 = jpegData.base64EncodedString()
                if base64.utf8.count <= budget {
                    return (base64, "image/jpeg")
                }
            }
        }
        return nil
    }

    /// Creates an orientation-corrected thumbnail no larger than `maxDimension` on its longest edge
    /// and encodes it as JPEG at `quality`; `nil` if the data can't be decoded or encoded.
    private static func downscaledJPEGData(from data: Data, maxDimension: CGFloat, quality: CGFloat) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else { return nil }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(mutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }

    /// Maps a file extension to its image MIME type (`application/octet-stream` if unknown).
    private static func imageMimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "tiff": return "image/tiff"
        case "bmp": return "image/bmp"
        default: return "application/octet-stream"
        }
    }
}
