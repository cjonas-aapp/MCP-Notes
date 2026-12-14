import SwiftUI

/// Progress of the current (or last) import run in ``ImportSettingsView``.
private enum ImportState: Equatable {
    /// No import has run since the view appeared; no status row is shown.
    case idle
    /// Import in progress. `total == 0` means the note list is still being fetched
    /// (Apple Notes: "Connecting to Apple Notes…").
    case importing(done: Int, total: Int)
    /// Finished. `skipped` counts files/notes that threw while being read or written.
    case done(imported: Int, skipped: Int)
    /// Aborted before importing anything; the associated value is a user-facing message.
    case failed(String)
}

/// The "Import" tab of ``SettingsView``: bulk-imports notes from a Markdown folder or directly
/// from Apple Notes into the current notes folder.
///
/// ## Flows
/// 1. **Markdown folder** — the user picks a folder with `NSOpenPanel`; every `.md` file is
///    collected recursively. Existing YAML frontmatter tags are kept (via ``FrontmatterParser``,
///    or a lenient fallback parser), local images referenced by the note are copied alongside
///    and rewritten to `![[filename]]` embeds.
/// 2. **Apple Notes** — launches Notes if needed, fetches every note (title, HTML body, folder)
///    with a single `NSAppleScript`, converts the HTML to Markdown with regular expressions, and
///    uses the folder name as the only tag (except the default "Notes" folder).
///
/// Every imported note gets a fresh `uid` and a filename sanitized to the same allowlist as
/// ``NoteFilenameValidator`` (max 200 characters), de-duplicated with a numeric suffix.
///
/// ## Writes bypass FileService/NoteStore (documented exception)
/// Imported files are new notes, not updates to notes tracked by ``NoteStore``, so this view
/// writes them directly into ``FileService/notesDirectoryURL`` with
/// `String.write(to:atomically:encoding:)` instead of going through ``FileService``. The store
/// picks them up through its directory watcher (debounced external reload), which also
/// schedules them for indexing.
///
/// ## Apple Events
/// `NSAppleScript` must run on the main thread (this view is main-actor isolated) and targets
/// Notes by bundle id (`tell application id "com.apple.Notes"`), not by name. The sandboxed app
/// needs both `automation.apple-events` and `temporary-exception.apple-events` entitlements on
/// macOS 26; a denied TCC prompt surfaces as AppleScript error -1743.
///
/// **macOS-only**.
struct ImportSettingsView: View {
    /// Drives the status row and disables both import buttons while an import is running.
    @State private var importState: ImportState = .idle

    /// `true` while ``importState`` is `.importing`.
    private var isImporting: Bool {
        guard case .importing = importState else { return false }
        return true
    }

    var body: some View {
        Form {
            Section("Markdown") {
                Text("Select a folder. All .md files are imported recursively.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Import Markdown Files…") {
                    selectAndImport(recursive: true, extensions: ["md"])
                }
                .disabled(isImporting)
            }
            Section("Apple Notes") {
                Text("Import directly from Apple Notes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Import from Apple Notes…") {
                    Task { await performAppleNotesImport() }
                }
                .disabled(isImporting)
            }
            if importState != .idle {
                Section {
                    importStatusRow
                }
            }
        }
        .formStyle(.grouped)
    }

    /// Status row rendered for every non-idle ``importState``: spinner with progress, success
    /// (green), partial success with skipped count (orange), or failure message (red).
    @ViewBuilder
    private var importStatusRow: some View {
        switch importState {
        case .idle:
            EmptyView()
        case .importing(let done, let total):
            HStack(spacing: 8) {
                ProgressView()
                    .scaleEffect(0.75)
                if total == 0 {
                    Text("Connecting to Apple Notes…")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Importing… \(done) / \(total)")
                        .foregroundStyle(.secondary)
                }
            }
        case .done(let imported, let skipped):
            if skipped == 0 {
                Label(String(localized: "\(imported) notes imported"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Label(String(localized: "\(imported) imported, \(skipped) skipped"), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        case .failed(let message):
            Label(message, systemImage: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }

    // MARK: - Markdown folder import

    /// Shows a modal folder picker and, if the user confirms, starts ``performImport(from:recursive:extensions:)``.
    /// - Parameters:
    ///   - recursive: Whether to descend into subfolders.
    ///   - extensions: Lowercased file extensions (without dot) to import.
    private func selectAndImport(recursive: Bool, extensions: [String]) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.prompt = "Import"
        panel.message = String(localized: "Choose a folder to import notes from")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await performImport(from: url, recursive: recursive, extensions: extensions) }
    }

    /// Imports every matching file under `sourceURL` into the notes folder, updating
    /// ``importState`` as it goes.
    ///
    /// Refuses to import from the notes folder itself (would duplicate every note). Progress is
    /// published and the main actor yielded every 10 files so the UI stays responsive. Per-file
    /// failures are counted as skipped rather than aborting the run. A single image cache is
    /// shared across the batch so attachments referenced by several notes are copied once.
    /// - Parameters:
    ///   - sourceURL: Folder chosen by the user.
    ///   - recursive: Whether to descend into subfolders.
    ///   - extensions: Lowercased file extensions to import.
    private func performImport(from sourceURL: URL, recursive: Bool, extensions: [String]) async {
        let destDir = FileService.notesDirectoryURL
        if sourceURL.resolvingSymlinksInPath() == destDir.resolvingSymlinksInPath() {
            importState = .failed(String(localized: "Cannot import from the current notes folder."))
            return
        }

        let files: [URL]
        do {
            files = try collectFiles(from: sourceURL, recursive: recursive, extensions: extensions)
        } catch {
            importState = .failed(error.localizedDescription)
            return
        }

        importState = .importing(done: 0, total: files.count)
        var imported = 0
        var skipped = 0
        var copiedImages: [String: String] = [:]

        for (i, fileURL) in files.enumerated() {
            if i % 10 == 0 {
                importState = .importing(done: i, total: files.count)
                await Task.yield()
            }
            do {
                try importFile(at: fileURL, to: destDir, copiedImages: &copiedImages)
                imported += 1
            } catch {
                skipped += 1
            }
        }

        importState = .done(imported: imported, skipped: skipped)
    }

    /// Lists the regular files under `root` whose extension is in `extensions`.
    ///
    /// Hidden files are skipped; in recursive mode package contents (e.g. `.app`, `.textbundle`)
    /// are skipped as well.
    /// - Returns: Matching file URLs in enumeration order.
    /// - Throws: Errors from `FileManager.contentsOfDirectory` (non-recursive mode only).
    private func collectFiles(from root: URL, recursive: Bool, extensions: [String]) throws -> [URL] {
        let fm = FileManager.default
        if recursive {
            var result: [URL] = []
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { return [] }
            for case let url as URL in enumerator {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                if extensions.contains(url.pathExtension.lowercased()) {
                    result.append(url)
                }
            }
            return result
        } else {
            return try fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ).filter { extensions.contains($0.pathExtension.lowercased()) }
        }
    }

    /// Converts one source file into an app note and writes it to `destDir`.
    ///
    /// Tags/body come from: HTML conversion for `.html` files, ``FrontmatterParser`` when the file
    /// has valid app-style frontmatter, otherwise ``extractTagsAndBody(from:)``. Any existing
    /// `uid` is discarded and a new one generated. Writes directly to disk (see the type
    /// discussion for why this bypasses ``FileService``).
    /// - Parameters:
    ///   - source: File to import.
    ///   - destDir: Notes folder.
    ///   - copiedImages: Batch-wide cache of source image path → copied filename.
    /// - Throws: Read (non-UTF-8 etc.) or write errors; the caller counts them as skipped.
    private func importFile(at source: URL, to destDir: URL, copiedImages: inout [String: String]) throws {
        let raw = try String(contentsOf: source, encoding: .utf8)
        let baseName = sanitizeFilename(source.deletingPathExtension().lastPathComponent)

        let tags: [String]
        var body: String
        if source.pathExtension.lowercased() == "html" {
            tags = []
            body = convertHTMLToMarkdown(raw)
        } else if let parsed = FrontmatterParser.parse(raw) {
            tags = parsed.tags
            body = parsed.body
        } else {
            (tags, body) = extractTagsAndBody(from: raw)
        }

        body = importImages(
            referencedIn: body,
            sourceDir: source.deletingLastPathComponent(),
            destDir: destDir,
            copiedImages: &copiedImages
        )

        let destURL = uniqueDestination(name: baseName, in: destDir)
        let content = FrontmatterParser.serialize(uid: UUID(), tags: tags, body: body)
        try content.write(to: destURL, atomically: true, encoding: .utf8)
    }

    /// Copies local image files referenced by `![[name]]` embeds or `![alt](path)` links into
    /// `destDir` and rewrites the references to the app's `![[name]]` embed format so they render.
    /// `copiedImages` is shared across the whole import batch so an attachment referenced by
    /// multiple notes is only copied once.
    ///
    /// Remote (`http(s)://`) and `data:` references are left untouched, as are references to
    /// files that don't exist or (for `![alt](path)`) don't have an image extension in
    /// ``importableImageExtensions``. Copied files get a sanitized, collision-free name.
    /// - Parameters:
    ///   - body: Markdown body of the note being imported.
    ///   - sourceDir: Folder of the source note; relative references are resolved against it.
    ///   - destDir: Notes folder images are copied into.
    ///   - copiedImages: Batch-wide cache of source image path → copied filename.
    /// - Returns: The body with rewritten image references.
    private func importImages(
        referencedIn body: String,
        sourceDir: URL,
        destDir: URL,
        copiedImages: inout [String: String]
    ) -> String {
        let nsBody = body as NSString
        let wholeRange = NSRange(location: 0, length: nsBody.length)
        var replacements: [(range: NSRange, replacement: String)] = []

        func resolvedSourceURL(fromReference ref: String) -> URL? {
            let decoded = ref.removingPercentEncoding ?? ref
            let lower = decoded.lowercased()
            guard !lower.hasPrefix("http://"), !lower.hasPrefix("https://"), !lower.hasPrefix("data:") else { return nil }
            return URL(fileURLWithPath: decoded, relativeTo: sourceDir).standardizedFileURL
        }

        func destinationFilename(forSourceImage sourceImageURL: URL) -> String? {
            if let cached = copiedImages[sourceImageURL.path] { return cached }
            guard FileManager.default.fileExists(atPath: sourceImageURL.path) else { return nil }

            let ext = sourceImageURL.pathExtension
            let base = sanitizeFilename(sourceImageURL.deletingPathExtension().lastPathComponent)
            var filename = ext.isEmpty ? base : "\(base).\(ext)"
            var candidate = destDir.appendingPathComponent(filename)
            var counter = 1
            while FileManager.default.fileExists(atPath: candidate.path) {
                filename = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
                candidate = destDir.appendingPathComponent(filename)
                counter += 1
            }
            guard (try? FileManager.default.copyItem(at: sourceImageURL, to: candidate)) != nil else { return nil }
            copiedImages[sourceImageURL.path] = filename
            return filename
        }

        MarkdownPatterns.imageWikilinkRx.enumerateMatches(in: body, range: wholeRange) { m, _, _ in
            guard let m else { return }
            let raw = nsBody.substring(with: m.range)
            let ref = String(raw.dropFirst(3).dropLast(2))
            guard let sourceURL = resolvedSourceURL(fromReference: ref),
                  let filename = destinationFilename(forSourceImage: sourceURL) else { return }
            replacements.append((m.range, "![[\(filename)]]"))
        }

        Self.markdownImageRx.enumerateMatches(in: body, range: wholeRange) { m, _, _ in
            guard let m, m.numberOfRanges > 1 else { return }
            var ref = nsBody.substring(with: m.range(at: 1))
            if let spaceIdx = ref.firstIndex(where: { $0 == " " || $0 == "\t" }) {
                ref = String(ref[..<spaceIdx])
            }
            guard Self.importableImageExtensions.contains((ref as NSString).pathExtension.lowercased()),
                  let sourceURL = resolvedSourceURL(fromReference: ref),
                  let filename = destinationFilename(forSourceImage: sourceURL) else { return }
            replacements.append((m.range, "![[\(filename)]]"))
        }

        guard !replacements.isEmpty else { return body }
        let mutable = NSMutableString(string: body)
        for (range, replacement) in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            mutable.replaceCharacters(in: range, with: replacement)
        }
        return mutable as String
    }

    /// Matches a standard Markdown image `![alt](target)`; capture group 1 is the target
    /// (which may include a trailing title, stripped by the caller).
    private static let markdownImageRx = try! NSRegularExpression(
        pattern: #"!\[[^\]\n]*\]\(([^)\n]+)\)"#)
    /// Extensions (lowercased) treated as images when rewriting `![alt](path)` references.
    private static let importableImageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "tiff", "bmp"]

    /// Lenient fallback frontmatter parser for files ``FrontmatterParser`` rejects
    /// (e.g. frontmatter from other apps without a `uid`).
    ///
    /// Recognizes `tags:` as an inline list (`[a, b]`) or a YAML block list (`- a` lines);
    /// all other frontmatter keys are dropped.
    /// - Parameter content: Raw file contents.
    /// - Returns: Extracted tags and the body after the closing `---`; if there is no complete
    ///   frontmatter block, no tags and the whole content as body.
    private func extractTagsAndBody(from content: String) -> (tags: [String], body: String) {
        let lines = content.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else {
            return ([], content.trimmingCharacters(in: .newlines))
        }
        var closingIndex: Int?
        for i in 1..<lines.count where lines[i].trimmingCharacters(in: .whitespaces) == "---" {
            closingIndex = i
            break
        }
        guard let end = closingIndex else {
            return ([], content.trimmingCharacters(in: .newlines))
        }

        let frontmatterLines = Array(lines[1..<end])
        let body = lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .init(charactersIn: "\n"))

        var tags: [String] = []
        var inBlockTags = false
        for line in frontmatterLines {
            if line.hasPrefix("tags:") {
                inBlockTags = false
                let value = line.dropFirst("tags:".count).trimmingCharacters(in: .whitespaces)
                if value.isEmpty {
                    inBlockTags = true
                } else if value.hasPrefix("["), value.hasSuffix("]") {
                    tags = String(value.dropFirst().dropLast())
                        .components(separatedBy: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                }
            } else if inBlockTags {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("- ") {
                    let tag = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    if !tag.isEmpty { tags.append(tag) }
                } else if !trimmed.isEmpty {
                    inBlockTags = false
                }
            }
        }
        return (tags, body)
    }

    /// Reduces `name` to the filename allowlist used by ``NoteFilenameValidator`` (Unicode
    /// letters, digits, space, `-`, `_`, `.`), trims whitespace and truncates to 200 characters.
    /// - Returns: The sanitized name, or `"Imported Note"` if nothing remains.
    private func sanitizeFilename(_ name: String) -> String {
        let allowed: CharacterSet = .letters.union(.decimalDigits).union(CharacterSet(charactersIn: " -_."))
        var sanitized = String(name.unicodeScalars.filter { allowed.contains($0) }.map(Character.init))
            .trimmingCharacters(in: .whitespaces)
        if sanitized.isEmpty { sanitized = "Imported Note" }
        return String(sanitized.prefix(200))
    }

    /// Returns `dir/name.md`, or `dir/name N.md` with the smallest `N ≥ 1` that doesn't exist yet,
    /// so imports never overwrite existing notes.
    private func uniqueDestination(name: String, in dir: URL) -> URL {
        var filename = name
        var url = dir.appendingPathComponent("\(filename).md")
        var counter = 1
        while FileManager.default.fileExists(atPath: url.path) {
            filename = "\(name) \(counter)"
            url = dir.appendingPathComponent("\(filename).md")
            counter += 1
        }
        return url
    }

    // MARK: - Apple Notes direct import

    /// Imports every note from Apple Notes into the notes folder, updating ``importState``.
    ///
    /// Launches Notes (by bundle id) and waits 2 s if it isn't running, fails if it isn't
    /// installed, then fetches all notes synchronously via ``fetchAppleNotes()`` on the main
    /// actor (which may trigger the Automation TCC prompt). Notes are written one by one with
    /// progress published every 10 notes; per-note failures are counted as skipped.
    private func performAppleNotesImport() async {
        importState = .importing(done: 0, total: 0)

        let isRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.apple.Notes"
        }
        if !isRunning {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Notes") {
                NSWorkspace.shared.open(url)
                try? await Task.sleep(for: .seconds(2))
            } else {
                importState = .failed(String(localized: "Apple Notes is not installed."))
                return
            }
        }

        await Task.yield()

        let notes: [AppleNoteData]
        do {
            notes = try fetchAppleNotes()
        } catch {
            importState = .failed(error.localizedDescription)
            return
        }

        guard !notes.isEmpty else {
            importState = .done(imported: 0, skipped: 0)
            return
        }

        importState = .importing(done: 0, total: notes.count)
        let destDir = FileService.notesDirectoryURL
        var imported = 0, skipped = 0

        for (i, note) in notes.enumerated() {
            if i % 10 == 0 { importState = .importing(done: i, total: notes.count); await Task.yield() }
            do { try importAppleNote(note, to: destDir); imported += 1 } catch { skipped += 1 }
        }
        importState = .done(imported: imported, skipped: skipped)
    }

    /// Runs an AppleScript that returns `{name, body, folderName}` for every note in every folder
    /// of Apple Notes.
    ///
    /// Must be called on the main thread (`NSAppleScript` requirement; satisfied by the view's
    /// main-actor isolation). Targets Notes by bundle id rather than by name. Blocks until the
    /// script finishes, which can take a while for large libraries.
    /// - Returns: One ``AppleNoteData`` per note; the body is Apple Notes' HTML.
    /// - Throws: ``ImportError/permissionDenied`` for AppleScript error -1743 (Automation access
    ///   denied), otherwise ``ImportError/scriptFailed(_:)`` with the script's error message.
    private func fetchAppleNotes() throws -> [AppleNoteData] {
        let source = """
        tell application id "com.apple.Notes"
            set output to {}
            repeat with aFolder in every folder
                set folderName to name of aFolder
                repeat with aNote in notes of aFolder
                    set end of output to {name of aNote, body of aNote, folderName}
                end repeat
            end repeat
            return output
        end tell
        """
        guard let script = NSAppleScript(source: source) else {
            throw ImportError.scriptFailed("Could not create NSAppleScript")
        }
        var errorInfo: NSDictionary?
        let descriptor = script.executeAndReturnError(&errorInfo)
        if let info = errorInfo {
            let code = info[NSAppleScript.errorNumber] as? Int ?? 0
            let msg  = info[NSAppleScript.errorMessage] as? String ?? "unknown"
            if code == -1743 { throw ImportError.permissionDenied }
            throw ImportError.scriptFailed(msg)
        }
        guard descriptor.numberOfItems > 0 else { return [] }
        var notes: [AppleNoteData] = []
        for i in 1...descriptor.numberOfItems {
            guard let noteDesc = descriptor.atIndex(i) else { continue }
            notes.append(AppleNoteData(
                title:  noteDesc.atIndex(1)?.stringValue ?? "",
                html:   noteDesc.atIndex(2)?.stringValue ?? "",
                folder: noteDesc.atIndex(3)?.stringValue ?? ""
            ))
        }
        return notes
    }

    /// Converts one Apple Notes note to Markdown and writes it to `destDir` with a fresh `uid`.
    ///
    /// The folder name becomes the single tag unless it is empty or the default "Notes" folder.
    /// Writes directly to disk (documented exception to going through ``FileService``).
    /// - Throws: Write errors; the caller counts them as skipped.
    private func importAppleNote(_ note: AppleNoteData, to destDir: URL) throws {
        let baseName = sanitizeFilename(note.title.isEmpty ? "Imported Note" : note.title)
        let tags: [String] = {
            let f = note.folder.trimmingCharacters(in: .whitespaces)
            guard !f.isEmpty, f.lowercased() != "notes" else { return [] }
            return [f]
        }()
        let body = convertHTMLToMarkdown(note.html)
        let destURL = uniqueDestination(name: baseName, in: destDir)
        let content = FrontmatterParser.serialize(uid: UUID(), tags: tags, body: body)
        try content.write(to: destURL, atomically: true, encoding: .utf8)
    }

    /// Best-effort, regex-based HTML → Markdown conversion for Apple Notes bodies (and `.html` files).
    ///
    /// Handles bold/italic/strikethrough, links, list items (always as `- `, ordered lists
    /// included), line breaks, `div`/`p` blocks and common HTML entities; strips every other tag
    /// and collapses runs of 3+ newlines. Not a full HTML parser — nested or malformed markup,
    /// tables and embedded images are not preserved.
    /// - Parameter html: Source HTML.
    /// - Returns: Markdown text with leading/trailing newlines trimmed.
    private func convertHTMLToMarkdown(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: "<head>[\\s\\S]*?</head>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "<html[^>]*>|</html>|<body[^>]*>|</body>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "<(b|strong)[^>]*>", with: "**", options: .regularExpression)
        text = text.replacingOccurrences(of: "</(b|strong)>", with: "**", options: .regularExpression)
        text = text.replacingOccurrences(of: "<(i|em)[^>]*>", with: "*", options: .regularExpression)
        text = text.replacingOccurrences(of: "</(i|em)>", with: "*", options: .regularExpression)
        text = text.replacingOccurrences(of: "<(s|strike|del)[^>]*>", with: "~~", options: .regularExpression)
        text = text.replacingOccurrences(of: "</(s|strike|del)>", with: "~~", options: .regularExpression)
        text = text.replacingOccurrences(
            of: "<a[^>]+href=[\"']([^\"']*)[\"'][^>]*>(.*?)</a>",
            with: "[$2]($1)",
            options: .regularExpression
        )
        text = text.replacingOccurrences(of: "<li[^>]*>", with: "- ", options: .regularExpression)
        text = text.replacingOccurrences(of: "</li>", with: "\n")
        text = text.replacingOccurrences(of: "</?[uo]l[^>]*>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<br[^>]*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<div[^>]*>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "</div>", with: "\n")
        text = text.replacingOccurrences(of: "<p[^>]*>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "</p>", with: "\n\n")
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, replacement) in [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&mdash;", "—"), ("&ndash;", "–"), ("&hellip;", "…")
        ] {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        while text.contains("\n\n\n") {
            text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return text.trimmingCharacters(in: .newlines)
    }
}

/// One note as returned by the Apple Notes AppleScript in `ImportSettingsView`.
private struct AppleNoteData: Sendable {
    /// Note title (Apple Notes `name`); may be empty.
    let title: String
    /// Note body as HTML (Apple Notes `body`).
    let html: String
    /// Name of the containing Apple Notes folder; used as the imported note's tag.
    let folder: String
}

/// Errors raised by the Apple Notes import.
private enum ImportError: LocalizedError {
    /// The AppleScript could not be created or failed; carries the script's error message.
    case scriptFailed(String)
    /// The user denied Automation access to Notes (AppleScript error -1743).
    case permissionDenied

    /// User-facing message shown in the import status row.
    var errorDescription: String? {
        switch self {
        case .scriptFailed(let msg): return msg
        case .permissionDenied: return String(localized: "Access to Apple Notes was denied. Enable it in System Settings → Privacy & Security → Automation.")
        }
    }
}
