import Foundation

/// Handles reading and writing note files from the notes directory.
///
/// Notes are stored as flat `.md` files — no subdirectories. The preferred
/// location is the app's iCloud Drive container; the local `~/Documents/MCP Notes`
/// directory is used as a fallback during development without iCloud configured.
///
/// Service layer: the only production conformance of ``FileServicing`` and the single gateway
/// for note disk I/O — app code should never read or write note files directly (exception:
/// `ImportSettingsView` writes brand-new imported files straight into ``notesDirectoryURL``).
/// ``NoteStore`` owns one instance; the App Intents create their own. The struct holds no
/// instance state; the notes-directory configuration lives in static members.
///
/// Directory resolution order (see ``notesDirectoryURL``): a user-chosen custom folder
/// (security-scoped bookmark on macOS, plain bookmark on iOS — there is no folder picker on iOS),
/// then iCloud Drive (`<ubiquity container>/Documents`), then `~/Documents/MCP Notes`.
/// Resolving iCloud via `FileManager.url(forUbiquityContainerIdentifier:)` can block for a long
/// time on first access — keep it off the main thread during launch.
///
/// File format and parsing are delegated to ``FrontmatterParser``. All writes are atomic
/// (temp file + replace), which swaps the file's inode — ``NoteStore`` must re-open its
/// per-file watcher afterwards. Implicitly `@MainActor` (app-target default isolation).
struct FileService: FileServicing {

    /// Creates a stateless file service; all configuration is static.
    init() {}

    /// Root directory where all note files are stored.
    /// Priority: custom user-chosen folder > iCloud Drive > ~/Documents/MCP Notes.
    ///
    /// Recomputed on every access (not cached, except for the active custom URL). The first
    /// access may resolve the custom bookmark (and start security-scoped access) or create the
    /// iCloud/local directory as a side effect. The iCloud lookup can block — avoid calling this
    /// on the main thread at launch.
    static var notesDirectoryURL: URL {
        if let url = activeCustomURL ?? resolveCustomNotesDirectory() {
            return url
        }
        if let icloudURL = icloudNotesURL() {
            return icloudURL
        }
        return localFallbackURL()
    }

    /// The currently active security-scoped custom directory URL, if set.
    ///
    /// Only reflects a bookmark that has already been resolved/activated in this process
    /// (via ``setCustomNotesDirectory(_:)`` or a prior ``notesDirectoryURL`` access).
    static var customNotesDirectoryURL: URL? { activeCustomURL }

    /// Persists `url` as a security-scoped bookmark and activates it immediately.
    ///
    /// Stops access to any previously active custom folder, stores the bookmark in
    /// `UserDefaults`, and starts security-scoped access to `url`. Callers should then call
    /// ``NoteStore/switchDirectory()`` so the store reloads from the new location.
    ///
    /// - Parameter url: Folder chosen by the user (e.g. via `NSOpenPanel` in `StorageSettingsView`).
    /// - Throws: Errors from creating the bookmark data.
    static func setCustomNotesDirectory(_ url: URL) throws {
        activeCustomURL?.stopAccessingSecurityScopedResource()
        activeCustomURL = nil
        let data = try url.bookmarkData(
            options: bookmarkCreationOptions,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        UserDefaults.standard.set(data, forKey: customBookmarkKey)
        _ = url.startAccessingSecurityScopedResource()
        activeCustomURL = url
    }

    /// Removes the custom directory bookmark and reverts to the default location.
    ///
    /// Stops security-scoped access and deletes the stored bookmark; does not move any files.
    /// Follow up with ``NoteStore/switchDirectory()``.
    static func clearCustomNotesDirectory() {
        activeCustomURL?.stopAccessingSecurityScopedResource()
        activeCustomURL = nil
        UserDefaults.standard.removeObject(forKey: customBookmarkKey)
    }

    /// Loads all notes, downloading any not-yet-local iCloud files first.
    /// Files download concurrently (one task per file) instead of relying on
    /// `String(contentsOf:)` to implicitly download each one in sequence — with many
    /// small notes that serial per-file network latency, not file size, is what makes
    /// a cold start slow on a freshly-signed-in device.
    ///
    /// Holds **every** note's body in memory — only `AppIntents/*` use this. ``NoteStore`` uses
    /// ``loadAllNotesMetadata()`` instead. Files that can't be read or lack valid frontmatter
    /// are silently skipped.
    ///
    /// - Returns: All notes, sorted by filename (`localizedCompare`, ascending).
    /// - Throws: If the notes directory can't be listed.
    func loadAllNotes() async throws -> [Note] {
        let files = try mdFiles()
        let notes = try await withThrowingTaskGroup(of: Note?.self) { group in
            for url in files {
                group.addTask { try await Self.readNote(at: url) }
            }
            var results: [Note] = []
            for try await note in group {
                if let note { results.append(note) }
            }
            return results
        }
        return notes.sorted { $0.filename.localizedCompare($1.filename) == .orderedAscending }
    }

    /// Same directory scan as `loadAllNotes()`, but reads only what's needed to build
    /// `NoteMetadata` (including a bounded `preview` snippet) — never keeps a full body around.
    ///
    /// Each file is still read and parsed in full, but its body is dropped once
    /// ``NoteMetadata/preview`` has been computed. Unreadable files and files without valid
    /// frontmatter are silently skipped. Used for cold start and external-change diffs.
    ///
    /// - Returns: Metadata for every note, sorted by filename (`localizedCompare`, ascending).
    /// - Throws: If the notes directory can't be listed.
    func loadAllNotesMetadata() async throws -> [NoteMetadata] {
        let files = try mdFiles()
        let metadata = try await withThrowingTaskGroup(of: NoteMetadata?.self) { group in
            for url in files {
                group.addTask { try await Self.readNoteMetadata(at: url) }
            }
            var results: [NoteMetadata] = []
            for try await item in group {
                if let item { results.append(item) }
            }
            return results
        }
        return metadata.sorted { $0.filename.localizedCompare($1.filename) == .orderedAscending }
    }

    /// Loads a single note's full content on demand — used by the editor and by anything that
    /// needs one note's body (indexing worker, rename cascade) without holding the whole vault.
    ///
    /// Downloads the file first if it is a not-yet-local iCloud item.
    ///
    /// - Parameter fileURL: Location of the `.md` file.
    /// - Returns: The parsed note with its full body.
    /// - Throws: `CocoaError(.fileReadCorruptFile)` if the file can't be read or has no valid
    ///   frontmatter.
    func loadNote(at fileURL: URL) async throws -> Note {
        guard let note = try await Self.readNote(at: fileURL) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return note
    }

    /// Non-hidden `.md` files directly inside ``notesDirectoryURL`` (no recursion).
    private func mdFiles() throws -> [URL] {
        let dir = Self.notesDirectoryURL
        return try FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.nameKey, .contentModificationDateKey, .creationDateKey],
            options: .skipsHiddenFiles
        ).filter { $0.pathExtension == "md" }
    }

    /// Reads and parses one note file (waiting for an iCloud download if needed).
    ///
    /// Filename comes from the URL; dates come from file-system attributes (falling back to
    /// `.distantPast`). Returns `nil` instead of throwing for unreadable or unparsable files.
    private static func readNote(at url: URL) async throws -> Note? {
        await waitForDownload(of: url)
        guard
            let content = try? String(contentsOf: url, encoding: .utf8),
            let parsed = FrontmatterParser.parse(content)
        else { return nil }

        let filename = url.deletingPathExtension().lastPathComponent
        let resourceValues = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        let modifiedAt = resourceValues?.contentModificationDate ?? .distantPast
        let createdAt = resourceValues?.creationDate ?? .distantPast
        return Note(
            id: parsed.uid,
            filename: filename,
            tags: parsed.tags,
            body: parsed.body,
            fileURL: url,
            isBookmarked: parsed.bookmarked,
            modifiedAt: modifiedAt,
            createdAt: createdAt
        )
    }

    /// Like `readNote(at:)` but returns ``NoteMetadata``; the parsed body is used only to
    /// build the preview and then discarded. Returns `nil` for unreadable or unparsable files.
    private static func readNoteMetadata(at url: URL) async throws -> NoteMetadata? {
        await waitForDownload(of: url)
        guard
            let content = try? String(contentsOf: url, encoding: .utf8),
            let parsed = FrontmatterParser.parse(content)
        else { return nil }

        let filename = url.deletingPathExtension().lastPathComponent
        let resourceValues = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        let modifiedAt = resourceValues?.contentModificationDate ?? .distantPast
        let createdAt = resourceValues?.creationDate ?? .distantPast
        return NoteMetadata(
            id: parsed.uid,
            filename: filename,
            tags: parsed.tags,
            fileURL: url,
            isBookmarked: parsed.bookmarked,
            modifiedAt: modifiedAt,
            createdAt: createdAt,
            preview: NoteMetadata.makePreview(from: parsed.body)
        )
    }

    /// No-op for local files and already-downloaded iCloud items. For an undownloaded
    /// ubiquitous item, triggers the download and polls its status instead of letting
    /// `String(contentsOf:)` block on an implicit download — each call runs in its own
    /// task, so many files download in parallel rather than one network round-trip at a time.
    private static func waitForDownload(of url: URL) async {
        guard
            let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
            status == .notDownloaded
        else { return }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        for _ in 0..<300 { // ~30s cap per file; falls through to a best-effort read after that
            try? await Task.sleep(for: .milliseconds(100))
            let current = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
            if current != .notDownloaded { return }
        }
    }

    /// Serializes `note` (frontmatter + body) and atomically writes it to ``Note/fileURL``.
    ///
    /// The note's ``Note/filename`` is not used — renaming is ``renameNote(_:to:)``'s job.
    /// The atomic write replaces the file's inode, so file watchers must be re-opened.
    ///
    /// - Parameter note: The full note to write.
    /// - Throws: File-system write errors.
    func saveNote(_ note: Note) throws {
        let content = FrontmatterParser.serialize(uid: note.id, tags: note.tags, isBookmarked: note.isBookmarked, body: note.body)
        try content.write(to: note.fileURL, atomically: true, encoding: .utf8)
    }

    /// Creates a new note file, appending a numeric suffix to avoid name collisions.
    ///
    /// Tries `baseName`, then `"baseName 1"`, `"baseName 2"`, … until no file with that name
    /// exists, and writes an empty note with a fresh `uid`.
    ///
    /// - Parameter baseName: Desired filename without `.md`.
    /// - Returns: The newly written note.
    /// - Throws: File-system write errors.
    func createNote(baseName: String = "New Note") throws -> Note {
        let dir = Self.notesDirectoryURL
        var filename = baseName
        var url = dir.appendingPathComponent("\(filename).md")
        var counter = 1
        while FileManager.default.fileExists(atPath: url.path) {
            filename = "\(baseName) \(counter)"
            url = dir.appendingPathComponent("\(filename).md")
            counter += 1
        }
        let note = Note(id: UUID(), filename: filename, tags: [], body: "", fileURL: url)
        try saveNote(note)
        return note
    }

    /// Rewrites just the `bookmarked` frontmatter flag, re-reading the file to preserve its
    /// current body/tags without requiring the caller to hold a full `Note`.
    ///
    /// - Parameters:
    ///   - isBookmarked: New flag value (`false` removes the `bookmarked` key).
    ///   - fileURL: Location of the `.md` file.
    /// - Throws: Read/write errors, or `CocoaError(.fileReadCorruptFile)` if the frontmatter
    ///   can't be parsed.
    func setBookmarked(_ isBookmarked: Bool, at fileURL: URL) throws {
        let content = try String(contentsOf: fileURL, encoding: .utf8)
        guard let parsed = FrontmatterParser.parse(content) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let newContent = FrontmatterParser.serialize(
            uid: parsed.uid, tags: parsed.tags, isBookmarked: isBookmarked, body: parsed.body
        )
        try newContent.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    /// Moves the note's file to the Trash (recoverable), rather than deleting it permanently.
    ///
    /// - Parameter metadata: The note to delete; only its ``NoteMetadata/fileURL`` is used.
    /// - Throws: File-system errors from `FileManager.trashItem(at:resultingItemURL:)`.
    func deleteNote(_ metadata: NoteMetadata) throws {
        try FileManager.default.trashItem(at: metadata.fileURL, resultingItemURL: nil)
    }

    /// Renames the note file on disk and returns updated metadata.
    ///
    /// Only moves the file (same directory, `<newName>.md`); file contents — including the
    /// `uid` — are untouched, and wikilinks in other notes are *not* rewritten (that cascade is
    /// done by ``NoteStore/renameNote(_:to:onComplete:)``). No validation is done here.
    ///
    /// - Parameters:
    ///   - metadata: The note to rename.
    ///   - newName: New filename without `.md`.
    /// - Returns: `metadata` with updated ``NoteMetadata/filename`` and ``NoteMetadata/fileURL``.
    /// - Throws: File-system errors, e.g. if a file with the new name already exists.
    func renameNote(_ metadata: NoteMetadata, to newName: String) throws -> NoteMetadata {
        let newURL = metadata.fileURL
            .deletingLastPathComponent()
            .appendingPathComponent("\(newName).md")
        try FileManager.default.moveItem(at: metadata.fileURL, to: newURL)
        var updated = metadata
        updated.filename = newName
        updated.fileURL = newURL
        return updated
    }

    // MARK: - Private

    /// `UserDefaults` key under which the custom folder's bookmark data is stored.
    private static let customBookmarkKey = "customNotesDirectoryBookmark"
    /// Custom folder currently under security-scoped access in this process (process-wide cache).
    private static var activeCustomURL: URL?

    /// `.withSecurityScope` bookmarks are a macOS-only concept (iOS apps are always
    /// sandboxed to their container, so plain bookmarks are sufficient there).
    private static var bookmarkCreationOptions: URL.BookmarkCreationOptions {
        #if os(macOS)
        return .withSecurityScope
        #else
        return []
        #endif
    }

    /// Resolution counterpart of `bookmarkCreationOptions` (`.withSecurityScope` on macOS only).
    private static var bookmarkResolutionOptions: URL.BookmarkResolutionOptions {
        #if os(macOS)
        return .withSecurityScope
        #else
        return []
        #endif
    }

    /// Resolves the stored custom-folder bookmark, starts security-scoped access, and caches it
    /// in `activeCustomURL`. Refreshes the bookmark if it is stale.
    /// - Returns: The custom folder, or `nil` if none is stored or it can't be resolved.
    private static func resolveCustomNotesDirectory() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: customBookmarkKey) else { return nil }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: bookmarkResolutionOptions,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        _ = url.startAccessingSecurityScopedResource()
        if isStale { try? setCustomNotesDirectory(url) }
        activeCustomURL = url
        return url
    }

    /// `<default ubiquity container>/Documents` (created if missing), or `nil` when iCloud is
    /// unavailable. **May block** for a long time on first access.
    private static func icloudNotesURL() -> URL? {
        guard let container = FileManager.default.url(
            forUbiquityContainerIdentifier: nil
        ) else { return nil }
        let url = container.appendingPathComponent("Documents")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `~/Documents/MCP Notes` (inside the sandbox container on sandboxed builds), created if
    /// missing. Used when no custom folder is set and iCloud is unavailable.
    private static func localFallbackURL() -> URL {
        let documents = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = documents.appendingPathComponent("MCP Notes")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
