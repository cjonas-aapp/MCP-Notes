import Foundation
import Observation

/// Progress of the RAG search index, as surfaced by ``NoteStore/indexingState``.
///
/// Drives the macOS-only `IndexingDot` in the sidebar and the status line in
/// `RAGSettingsView`. On iOS the ``NoOpNoteIndexer`` is used, so the state still advances
/// (e.g. to `.ready(count: 0)`) but has no visible UI.
enum IndexingState {
    /// Nothing has happened yet (fresh store, or right after ``NoteStore/switchDirectory()``).
    case idle
    /// The index worker is processing notes. `indexed` is the number already handled in the
    /// current run, `total` the number handled plus those still queued — both are
    /// approximate when notes are added to the queue mid-run.
    case indexing(indexed: Int, total: Int)
    /// The queue is drained; `count` is the number of notes currently in the index.
    case ready(count: Int)
    /// Loading the notes directory failed during ``NoteStore/load()``.
    case failed

    /// `true` only for ``indexing(indexed:total:)``.
    var isIndexing: Bool {
        if case .indexing = self { return true }
        return false
    }
}

/// Central data store for all notes. Injected as an environment object
/// so every view in the hierarchy shares the same instance.
///
/// `NoteStore` is the single source of truth for the app's notes and sits in the ViewModel
/// layer: Views read from it (`@Environment(NoteStore.self)`) and write back through its
/// methods; it in turn talks to ``FileServicing`` (disk I/O) and ``NoteIndexing`` (RAG/FTS
/// index — ``NoteIndexer`` on macOS, ``NoOpNoteIndexer`` on iOS). It is created once in
/// ``MCPNotesApp`` and is implicitly `@MainActor` (the app target's default actor isolation).
///
/// ## Lazy body loading
/// ``notes`` holds only metadata — no body — for every note, always. Full note content (`body`)
/// is loaded from disk on demand (``loadFullNote(_:)``) and expected to be resident for at most
/// one note at a time: the note open in the editor, or transiently inside a loop that reads,
/// checks, and discards one note's body before moving to the next (rename cascade, wikilink
/// unlinking on delete, content search, indexing worker).
///
/// ## Indexing
/// Most changes go through the per-note debounce `scheduleIndexing(for:)` — default
/// **300 s** (`indexDebounceDuration`, injectable for tests) — which only hands a note to the
/// serial index queue once edits to it have settled. The queue worker reads each body from disk
/// right before calling ``NoteIndexing/indexNoteIfChanged(_:)``, so unchanged notes skip ML
/// inference. Exceptions: ``createNote()`` indexes immediately and ``reindexAll()`` clears the
/// index and enqueues every note without debounce.
///
/// ## External changes
/// A directory watcher (`.write`/`.link`) plus a per-file watcher for every note
/// (`.write`/`.extend`/`.rename`/`.delete`) trigger ``scheduleExternalReload()`` (1 s debounce)
/// → ``reloadExternalChanges()``. Per-file watchers must be re-opened after every write to a
/// note because atomic replaces swap the inode out from under the open file descriptor.
///
/// ## Launch
/// ``load()`` reads metadata inside `Task.detached`, because resolving the iCloud container can
/// block long enough to trip iOS's scene-creation watchdog if done on the main actor.
@Observable
final class NoteStore {
    /// Metadata for every note in the notes directory, sorted by filename
    /// (`localizedCompare`, ascending). Never contains bodies.
    ///
    /// Setting it rebuilds ``allTags``.
    var notes: [NoteMetadata] = [] {
        didSet { rebuildAllTags() }
    }
    /// True until the initial cold-start load completes; drives a small spinner in
    /// SidebarView's toolbar. The note list itself is shown immediately, so this never
    /// blocks already-loaded notes from appearing.
    /// Stays true for at least 1s even on fast (non-iCloud) loads to avoid a flash.
    var isLoading: Bool = true
    /// Current progress of the search index; see ``IndexingState``.
    var indexingState: IndexingState = .idle
    /// True when the search index had to be rebuilt due to corruption or inconsistency.
    /// Cleared when the user manually triggers a full re-index.
    var indexWasRecovered: Bool = false

    // MARK: - Navigation history

    // Navigation history — back/forward like a browser
    /// Visited note IDs in order. Forward entries beyond `navIndex` are truncated when a new
    /// note is selected (browser semantics).
    @ObservationIgnored private var navHistory: [UUID] = []
    /// Position of the current note in `navHistory`; `-1` when the history is empty.
    @ObservationIgnored private var navIndex: Int = -1
    /// Set while back/forward (or a programmatic reselection after deletion) changes
    /// ``selectedNoteID``, so that change is not recorded as a new history entry.
    @ObservationIgnored private var isNavigating: Bool = false
    /// Set while ``renameNote(_:to:onComplete:)`` is running; suppresses
    /// ``reloadExternalChanges()`` so the rename's own file writes aren't misread as external edits.
    @ObservationIgnored private var isRenaming: Bool = false

    /// Whether ``navigateBack()`` has an earlier entry to go to.
    private(set) var canNavigateBack: Bool = false
    /// Whether ``navigateForward()`` has a later entry to go to.
    private(set) var canNavigateForward: Bool = false

    /// Backing storage for ``selectedNoteID``; observation is driven manually by its accessors.
    @ObservationIgnored private var _selectedNoteID: UUID?
    /// ID of the note currently shown in the editor (`nil` = nothing selected).
    ///
    /// Custom accessors keep `@Observable` tracking (`access`/`withMutation`) while also
    /// recording every user-driven change to a *different* note in the browser-style history
    /// (unless `isNavigating` is set).
    var selectedNoteID: UUID? {
        get {
            access(keyPath: \.selectedNoteID)
            return _selectedNoteID
        }
        set {
            withMutation(keyPath: \.selectedNoteID) {
                let old = _selectedNoteID
                _selectedNoteID = newValue
                if !isNavigating, let id = newValue, id != old {
                    if navIndex < navHistory.count - 1 {
                        navHistory = Array(navHistory.prefix(navIndex + 1))
                    }
                    navHistory.append(id)
                    navIndex = navHistory.count - 1
                    updateNavState()
                }
            }
        }
    }

    /// Selects the previous note in the navigation history, if any, without recording a new entry.
    func navigateBack() {
        guard canNavigateBack else { return }
        isNavigating = true
        navIndex -= 1
        selectedNoteID = navHistory[navIndex]
        isNavigating = false
        updateNavState()
    }

    /// Selects the next note in the navigation history, if any, without recording a new entry.
    func navigateForward() {
        guard canNavigateForward else { return }
        isNavigating = true
        navIndex += 1
        selectedNoteID = navHistory[navIndex]
        isNavigating = false
        updateNavState()
    }

    /// Recomputes ``canNavigateBack`` / ``canNavigateForward`` from `navIndex` and `navHistory`.
    private func updateNavState() {
        canNavigateBack = navIndex > 0
        canNavigateForward = navIndex < navHistory.count - 1
    }

    // MARK: - Dependencies & internal state

    /// Disk I/O for notes (``FileService`` in production, a mock in tests).
    private let fileService: any FileServicing
    /// Search/RAG index (``NoteIndexer`` on macOS, ``NoOpNoteIndexer`` on iOS, a mock in tests).
    private let indexer: any NoteIndexing

    /// Watches the notes directory itself for added/removed/renamed entries.
    private var directoryWatcher: DispatchSourceFileSystemObject?
    /// File descriptor backing ``directoryWatcher``; closed by the source's cancel handler.
    private var watcherFD: Int32 = -1
    /// Per-note file watchers. The directory-level watcher only fires on dirent changes
    /// (add/remove/rename) — a plain in-place write to an existing file's contents (which is
    /// how iCloud sync sometimes updates an already-materialized note) never touches the
    /// directory's own vnode and is invisible to it. Watching each note's file directly closes
    /// that gap. Any write — ours or iCloud's — that replaces the file atomically also swaps
    /// out the underlying inode, which stales the open fd, so watchers are always torn down
    /// and reopened rather than reused.
    private var fileWatchers: [UUID: DispatchSourceFileSystemObject] = [:]
    /// Pending debounced ``reloadExternalChanges()`` call; replaced on every watcher event.
    private var reloadTask: Task<Void, Never>?
    /// FIFO of notes waiting to be indexed, deduplicated by ID. Metadata only — bodies are read
    /// by the worker one at a time.
    private var noteIndexQueue: [NoteMetadata] = []
    /// The single worker draining ``noteIndexQueue``; `nil` when idle.
    private var indexWorkerTask: Task<Void, Never>?
    /// Per-note debounce for handing an edited note off to the (expensive, ML-backed) indexer —
    /// separate from EditorViewModel's own 1s autosave-to-disk debounce. Without this, a note
    /// that keeps getting edited in bursts more than 1s apart would re-embed on every single
    /// pause; this only enqueues once edits actually stop for `indexDebounceDuration`.
    private var indexDebounceTasks: [UUID: Task<Void, Never>] = [:]
    /// How long a note must go unchanged before it's handed to the index queue (default 300 s).
    private let indexDebounceDuration: Duration

    /// Creates the store. Does not touch the disk — call ``load()`` afterwards.
    ///
    /// - Parameters:
    ///   - fileService: Disk I/O implementation; defaults to ``FileService``.
    ///   - indexer: Search index; ``NoteIndexer`` on macOS, ``NoOpNoteIndexer`` on iOS.
    ///   - indexDebounceDuration: Per-note indexing debounce. Tests pass `.zero` so indexing
    ///     happens during the test instead of 300 s later.
    init(fileService: any FileServicing = FileService(),
                indexer: any NoteIndexing,
                indexDebounceDuration: Duration = .seconds(300)) {
        self.fileService = fileService
        self.indexer = indexer
        self.indexDebounceDuration = indexDebounceDuration
    }

    deinit {
        directoryWatcher?.cancel()
        // watcherFD is closed by setCancelHandler — do not close it here
        for source in fileWatchers.values { source.cancel() }
        reloadTask?.cancel()
        for task in indexDebounceTasks.values { task.cancel() }
    }

    /// Metadata of the note matching ``selectedNoteID``, or `nil` if none/unknown.
    var selectedNote: NoteMetadata? {
        notes.first { $0.id == selectedNoteID }
    }

    /// Every distinct tag across ``notes``, sorted ascending. Rebuilt whenever ``notes`` changes
    /// (only reassigned when the result actually differs, to avoid spurious view updates).
    private(set) var allTags: [String] = []

    /// Notes with ``NoteMetadata/isBookmarked`` set, in ``notes`` order (the Favorites list).
    var bookmarkedNotes: [NoteMetadata] {
        notes.filter(\.isBookmarked)
    }

    // MARK: - Loading

    /// Cold-start load: reads all note metadata, syncs the index, and starts file watching.
    ///
    /// Returns once ``notes`` is populated; ``isLoading`` is cleared afterwards (after at least
    /// 1 s). Also called by ``switchDirectory()``.
    func load() async {
        let start = ContinuousClock.now
        await loadNotes()
        dismissLoadingIndicator(after: start)
    }

    /// Implementation of ``load()``.
    ///
    /// 1. Loads metadata off the main actor (`Task.detached`; see the iOS watchdog note on
    ///    ``NoteStore``). On failure sets ``indexingState`` to `.failed` and returns.
    /// 2. Loads the persisted index; flags ``indexWasRecovered`` if it had to be reset.
    /// 3. Removes index entries for notes deleted while the app was closed.
    /// 4. Schedules (debounced) indexing for every note — unchanged notes are skipped later
    ///    by ``NoteIndexing/indexNoteIfChanged(_:)``.
    /// 5. Starts the directory watcher and per-file watchers.
    private func loadNotes() async {
        do {
            // Resolving the notes directory can block for a while on first access
            // (e.g. FileManager.url(forUbiquityContainerIdentifier:) establishing the
            // iCloud container) — run off the main actor so app launch never stalls
            // long enough to trip the system's scene-creation watchdog.
            let fs = fileService
            notes = try await Task.detached(priority: .userInitiated) {
                try await fs.loadAllNotesMetadata()
            }.value
        } catch {
            indexingState = .failed
            return
        }
        let recovered = await indexer.loadFromDisk()
        if recovered { indexWasRecovered = true }

        // Remove index entries for notes deleted while the app was closed.
        let loadedIDs = Set(notes.map(\.id))
        let orphanedIDs = await indexer.allIndexedIDs().subtracting(loadedIDs)
        for id in orphanedIDs { await indexer.removeNote(id: id) }

        if !notes.isEmpty {
            scheduleIndexing(for: notes)
        } else {
            indexingState = .ready(count: 0)
        }
        startWatchingNotesDirectory()
        watchFiles(notes)
    }

    /// Clears `isLoading`, holding the preloader up to a 1s minimum so it never just flashes.
    /// Runs detached from `load()` so callers (incl. tests) awaiting `load()` aren't delayed.
    private func dismissLoadingIndicator(after start: ContinuousClock.Instant) {
        let minimumDuration = Duration.seconds(1)
        let elapsed = ContinuousClock.now - start
        guard elapsed < minimumDuration else {
            isLoading = false
            return
        }
        Task { [weak self] in
            try? await Task.sleep(for: minimumDuration - elapsed)
            self?.isLoading = false
        }
    }

    /// Loads a note's full content on demand — the only place in the app that should hold a
    /// note's `body` for longer than a single local scope (the editor, for as long as that
    /// note stays open).
    ///
    /// - Parameter metadata: The note to load; only its ``NoteMetadata/fileURL`` is used.
    /// - Returns: The note including its full body, freshly read from disk.
    /// - Throws: Any error from ``FileServicing/loadNote(at:)`` (missing file, parse failure).
    func loadFullNote(_ metadata: NoteMetadata) async throws -> Note {
        try await fileService.loadNote(at: metadata.fileURL)
    }

    // MARK: - CRUD

    /// Creates a new empty note named "New Note" (uniquified by ``FileService``), selects it, and
    /// indexes it immediately (the only path that bypasses the indexing debounce).
    ///
    /// Side effects: writes a new file, starts a per-file watcher, updates ``selectedNoteID``
    /// (and thus navigation history). Errors are currently swallowed.
    func createNote() async {
        do {
            let note = try fileService.createNote(baseName: "New Note")
            let metadata = NoteMetadata(note)
            notes.append(metadata)
            sortNotes()
            watchFiles([metadata])
            selectedNoteID = note.id
            try? await indexer.indexNote(note)
            indexingState = .ready(count: await indexer.indexedCount())
        } catch {
            // TODO: surface error to user
        }
    }

    /// Persists an edited note — called by the editor's debounced autosave.
    ///
    /// Updates the in-memory metadata synchronously, then in a `Task` saves the file, refreshes
    /// ``NoteMetadata/modifiedAt`` from the written file (so the next external-reload diff doesn't
    /// mistake our own save for an external change), re-opens the file watcher, and schedules
    /// debounced indexing.
    ///
    /// The bookmark flag is taken from the store, not from `updated`, so a bookmark toggled while
    /// the editor held an older copy is never overwritten. Notes not present in ``notes`` are
    /// ignored. Save errors are currently swallowed.
    ///
    /// - Parameter updated: The full note as edited (body included).
    func updateNote(_ updated: Note) {
        guard let index = notes.firstIndex(where: { $0.id == updated.id }) else { return }
        var merged = updated
        merged.isBookmarked = notes[index].isBookmarked
        notes[index] = NoteMetadata(merged)
        sortNotes()
        Task {
            // TODO: surface errors to user
            try? fileService.saveNote(merged)
            guard let idx = notes.firstIndex(where: { $0.id == merged.id }) else { return }
            // Refresh modifiedAt from the file we just wrote so the next external-reload
            // tick (mtime diff) doesn't mistake our own save for an external change.
            if let mtime = try? merged.fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                notes[idx].modifiedAt = mtime
            }
            watchFiles([notes[idx]])
            scheduleIndexing(for: notes[idx])
        }
    }

    /// Deletes a note and cleans up everything that referenced it.
    ///
    /// Synchronously: stops its watcher, cancels its pending indexing, removes it from ``notes``
    /// and the navigation history, and — if it was selected — selects the current history entry
    /// or the first note. Then, in a `Task`: deletes the file, removes it from the index, and
    /// strips `[[filename]]` wikilinks to it from all other notes (see `unlinkWikilinks(to:)`).
    ///
    /// - Parameter note: The note to delete.
    func deleteNote(_ note: NoteMetadata) {
        stopWatchingFile(id: note.id)
        indexDebounceTasks.removeValue(forKey: note.id)?.cancel()
        notes.removeAll { $0.id == note.id }

        navHistory.removeAll { $0 == note.id }
        navIndex = navHistory.isEmpty ? -1 : min(navIndex, navHistory.count - 1)
        updateNavState()

        if selectedNoteID == note.id {
            isNavigating = true
            selectedNoteID = navIndex >= 0 ? navHistory[navIndex] : notes.first?.id
            isNavigating = false
        }

        Task {
            // TODO: surface errors to user
            try? fileService.deleteNote(note)
            await indexer.removeNote(id: note.id)
            await unlinkWikilinks(to: note.filename)
            indexingState = .ready(count: await indexer.indexedCount())
        }
    }

    /// Removes `[[filename]]` entirely from every other note so deleted
    /// notes don't leave dead links behind. `![[...]]` embeds are left alone. Like the
    /// rename cascade, loads/rewrites one note at a time.
    ///
    /// Matching is case-insensitive and ignores surrounding whitespace inside the brackets.
    /// Each modified note is saved, its metadata/watcher refreshed, and debounced indexing
    /// scheduled.
    ///
    /// - Parameter filename: Filename (without `.md`) of the deleted note.
    private func unlinkWikilinks(to filename: String) async {
        let pattern = /(!?)\[\[([^\]\n]+)\]\]/
        let target = filename.lowercased()
        var changed: [NoteMetadata] = []
        for metadata in notes {
            guard var n = try? await fileService.loadNote(at: metadata.fileURL) else { continue }
            var mutated = false
            let newBody = n.body.replacing(pattern) { match in
                let inner = match.output.2.trimmingCharacters(in: .whitespaces)
                guard match.output.1.isEmpty, inner.lowercased() == target else {
                    return String(match.output.0)
                }
                mutated = true
                return ""
            }
            guard mutated else { continue }
            n.body = newBody
            try? fileService.saveNote(n)
            let updated = NoteMetadata(n)
            if let idx = notes.firstIndex(where: { $0.id == n.id }) {
                notes[idx] = updated
            }
            watchFiles([updated])
            changed.append(updated)
        }
        if !changed.isEmpty { scheduleIndexing(for: changed) }
    }

    /// Renames a note's file and rewrites `[[oldName]]` wikilinks in every other note to
    /// `[[newName]]` (case-insensitive match).
    ///
    /// Runs asynchronously in a main-actor `Task`; `isRenaming` suppresses external-reload
    /// handling for the duration. The cascade loads, rewrites and saves candidate notes one at a
    /// time, so at most one other note's body is resident. The renamed note and every rewritten
    /// note get fresh file watchers and debounced indexing. Validation of `newName` is the
    /// caller's job (see ``NoteFilenameValidator``); an empty name is ignored.
    ///
    /// - Parameters:
    ///   - note: The note to rename.
    ///   - newName: New filename without the `.md` extension.
    ///   - onComplete: Called on the main actor with the filenames of notes whose wikilinks were
    ///     rewritten (empty if the rename itself failed).
    func renameNote(_ note: NoteMetadata, to newName: String, onComplete: (@MainActor (_ updatedNoteFilenames: [String]) -> Void)? = nil) {
        guard !newName.isEmpty else { return }
        let oldName = note.filename
        Task { @MainActor in
            isRenaming = true
            defer { isRenaming = false }

            // TODO: surface errors to user
            guard let renamedMetadata = try? fileService.renameNote(note, to: newName) else {
                onComplete?([])
                return
            }
            if let index = notes.firstIndex(where: { $0.id == note.id }) {
                notes[index] = renamedMetadata
                sortNotes()
            }
            watchFiles([renamedMetadata])
            var notesToEnqueue = [renamedMetadata]

            let pattern = /\[\[([^\]]+)\]\]/
            var updatedFilenames: [String] = []
            // Read/check/save one candidate at a time so at most one other note's body is
            // ever resident in memory during the cascade, regardless of vault size.
            let candidates = notes.filter { $0.id != note.id }
            for metadata in candidates {
                guard var n = try? await fileService.loadNote(at: metadata.fileURL) else { continue }
                var mutated = false
                let newBody = n.body.replacing(pattern) { match in
                    let inner = match.output.1.trimmingCharacters(in: .whitespaces)
                    guard inner.lowercased() == oldName.lowercased() else {
                        return String(match.output.0)
                    }
                    mutated = true
                    return "[[\(newName)]]"
                }
                guard mutated else { continue }
                n.body = newBody
                try? fileService.saveNote(n)
                let updatedMetadata = NoteMetadata(n)
                if let idx = notes.firstIndex(where: { $0.id == n.id }) {
                    notes[idx] = updatedMetadata
                }
                watchFiles([updatedMetadata])
                updatedFilenames.append(n.filename)
                notesToEnqueue.append(updatedMetadata)
            }
            // Indexing runs off the rename path through the same per-note debounce as edits
            // (see scheduleIndexing) so the rename itself isn't blocked on ML embedding.
            scheduleIndexing(for: notesToEnqueue)
            onComplete?(updatedFilenames)
        }
    }

    /// Stops the directory watcher, clears in-memory state, and reloads from the current
    /// `FileService.notesDirectoryURL`. Call after changing the notes directory.
    ///
    /// Also cancels pending indexing debounces and resets selection, navigation history,
    /// ``indexingState`` and ``indexWasRecovered`` before calling ``load()``.
    func switchDirectory() async {
        directoryWatcher?.cancel()
        directoryWatcher = nil
        stopWatchingAllFiles()
        for task in indexDebounceTasks.values { task.cancel() }
        indexDebounceTasks.removeAll()
        notes = []
        selectedNoteID = nil
        navHistory = []
        navIndex = -1
        updateNavState()
        indexingState = .idle
        indexWasRecovered = false
        await load()
    }

    /// Wipes the search index and re-indexes every note immediately (no debounce).
    ///
    /// Triggered by the "re-index" button in `RAGSettingsView`; clears ``indexWasRecovered``.
    /// No-op when there are no notes.
    func reindexAll() async {
        guard !notes.isEmpty else { return }
        indexWasRecovered = false
        await indexer.resetAndClearIndex()
        indexingState = .indexing(indexed: 0, total: notes.count)
        enqueueNotes(notes)
    }

    // MARK: - Search

    /// Hybrid (vector + BM25) index search returning note IDs, best first.
    ///
    /// Always empty on iOS (``NoOpNoteIndexer``).
    ///
    /// - Parameters:
    ///   - query: Free-text query.
    ///   - limit: Maximum number of results.
    /// - Returns: Matching note IDs in rank order.
    /// - Throws: Embedding errors from the indexer.
    func search(query: String, limit: Int = 10) async throws -> [UUID] {
        try await indexer.search(query: query, limit: limit)
    }

    /// Like ``search(query:limit:)`` but includes a similarity score per hit — powers the
    /// sidebar's "Related" search section (shown as a percentage). Always empty on iOS.
    ///
    /// - Parameters:
    ///   - query: Free-text query.
    ///   - limit: Maximum number of results.
    /// - Returns: `(id, score)` pairs, best first.
    /// - Throws: Embedding errors from the indexer.
    func searchRanked(query: String, limit: Int = 10) async throws -> [(id: UUID, score: Float)] {
        try await indexer.searchRanked(query: query, limit: limit)
    }

    /// Plain-substring "Content" search: reads candidate notes' bodies from disk one at a time,
    /// checking for a match and discarding the body immediately after — never holds more than
    /// one candidate's body in memory, and preserves exact substring semantics (unlike a
    /// token-based FTS index) on both platforms.
    ///
    /// A note matches if its (markdown-stripped) body contains `query` case-insensitively —
    /// yielding a snippet via ``SnippetBuilder`` — or, failing that, if any tag contains it
    /// (yielding a match with a `nil` snippet). Debouncing is the caller's (`SidebarView`'s) job.
    ///
    /// - Parameters:
    ///   - query: Search text; empty returns no results.
    ///   - candidates: Notes to scan, typically those not already shown in the Title section.
    /// - Returns: Matches in `candidates` order.
    func searchNoteBodies(query: String, in candidates: [NoteMetadata]) async -> [BodySearchMatch] {
        guard !query.isEmpty else { return [] }
        let lowerQuery = query.lowercased()
        var results: [BodySearchMatch] = []
        for metadata in candidates {
            guard let note = try? await fileService.loadNote(at: metadata.fileURL) else { continue }
            if let match = SnippetBuilder.match(in: note.body, query: query) {
                results.append(BodySearchMatch(metadata: metadata, match: match))
            } else if metadata.tags.contains(where: { $0.lowercased().contains(lowerQuery) }) {
                results.append(BodySearchMatch(metadata: metadata, match: nil))
            }
            // `note` goes out of scope here — at most one body in memory during this loop.
        }
        return results
    }

    /// IDs of notes that `noteID` links to via `[[wikilinks]]`, as recorded in the index.
    /// Reflects the last indexed state (may lag edits by the indexing debounce); empty on iOS.
    func outgoingLinks(from noteID: UUID) async -> [UUID] {
        await indexer.outgoingLinks(from: noteID)
    }

    /// IDs of notes whose `[[wikilinks]]` point to `noteID` (backlinks), from the index.
    /// Reflects the last indexed state; empty on iOS.
    func incomingLinks(to noteID: UUID) async -> [UUID] {
        await indexer.incomingLinks(to: noteID)
    }

    /// Every wikilink edge in the index — feeds the macOS-only `WikilinkGraphView`.
    func allWikilinkEdges() async -> [(source: UUID, target: UUID)] {
        await indexer.allLinks()
    }

    // MARK: - Bookmarks

    /// Flips a note's bookmark flag.
    ///
    /// Updates ``notes`` synchronously, then writes the `bookmarked` frontmatter key via
    /// ``FileServicing/setBookmarked(_:at:)`` (no body needed) and re-opens the file watcher.
    /// Does not schedule indexing. Unknown IDs are ignored.
    ///
    /// - Parameter noteID: The note to toggle.
    func toggleBookmark(for noteID: UUID) {
        guard let index = notes.firstIndex(where: { $0.id == noteID }) else { return }
        notes[index].isBookmarked.toggle()
        let metadata = notes[index]
        Task {
            try? fileService.setBookmarked(metadata.isBookmarked, at: metadata.fileURL)
            watchFiles([metadata])
        }
    }

    // MARK: - Private

    /// Debounces handing off a batch of notes to `scheduleIndexing(for: NoteMetadata)` — used by
    /// cold-start load, the rename wikilink cascade, and external-change reloads, so none of
    /// those paths bypass the per-note debounce below.
    private func scheduleIndexing(for notesToSchedule: [NoteMetadata]) {
        for note in notesToSchedule {
            scheduleIndexing(for: note)
        }
    }

    /// Debounces handing a note to `enqueueNotes` by `indexDebounceDuration` — separate from
    /// `EditorViewModel`'s own 1s autosave-to-disk debounce: the note is already saved to disk
    /// by the time this runs (or, for load/rename/external-change callers, was never dirty to
    /// begin with), so cancelling and rescheduling here only delays the (costly) ML embedding
    /// step. Rescheduling this same note (an edit, a rename, another external change) within the
    /// debounce window resets the timer, so it only gets enqueued once things settle.
    private func scheduleIndexing(for metadata: NoteMetadata) {
        indexDebounceTasks[metadata.id]?.cancel()
        indexDebounceTasks[metadata.id] = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.indexDebounceDuration)
            guard !Task.isCancelled else { return }
            self.indexDebounceTasks[metadata.id] = nil
            // Look up fresh in case the note was renamed/edited again while we were waiting.
            guard let current = self.notes.first(where: { $0.id == metadata.id }) else { return }
            let indexed = await self.indexer.indexedCount()
            self.indexingState = .indexing(indexed: indexed, total: indexed + 1)
            self.enqueueNotes([current])
        }
    }

    /// Appends notes to the per-note index queue, deduplicating by ID, and starts the
    /// worker task if it is not already running. The worker reads each note's body from disk
    /// immediately before indexing it (never holding more than one body at a time, even during
    /// a full cold-start index of a large vault) and calls indexNoteIfChanged() so notes whose
    /// body and tags haven't changed are skipped without ML inference.
    private func enqueueNotes(_ notes: [NoteMetadata]) {
        for note in notes {
            noteIndexQueue.removeAll { $0.id == note.id }
            noteIndexQueue.append(note)
        }
        guard indexWorkerTask == nil else { return }
        // .utility: visible progress (settings-icon indicator) but shouldn't compete with
        // UI-critical work for scheduling.
        indexWorkerTask = Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            var processed = 0
            while !self.noteIndexQueue.isEmpty {
                let metadata = self.noteIndexQueue.removeFirst()
                processed += 1
                if let note = try? await self.fileService.loadNote(at: metadata.fileURL) {
                    try? await self.indexer.indexNoteIfChanged(note)
                }
                let remaining = self.noteIndexQueue.count
                if remaining > 0 {
                    self.indexingState = .indexing(indexed: processed, total: processed + remaining)
                }
            }
            self.indexingState = .ready(count: await self.indexer.indexedCount())
            self.indexWorkerTask = nil
        }
    }

    /// Keeps ``notes`` sorted by filename (`localizedCompare`, ascending).
    private func sortNotes() {
        notes.sort { $0.filename.localizedCompare($1.filename) == .orderedAscending }
    }

    /// Recomputes ``allTags`` from ``notes``; called from the `notes` `didSet`.
    private func rebuildAllTags() {
        let rebuilt = Array(Set(notes.flatMap(\.tags))).sorted()
        if rebuilt != allTags { allTags = rebuilt }
    }

    // MARK: - File watching

    /// Opens a `DispatchSource` on ``FileService/notesDirectoryURL`` for `.write`/`.link` events
    /// (entries added, removed or renamed), each of which triggers ``scheduleExternalReload()``.
    /// Silently does nothing if the directory can't be opened.
    private func startWatchingNotesDirectory() {
        let dir = FileService.notesDirectoryURL
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        watcherFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .link],
            queue: .global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleExternalReload()
            }
        }
        source.setCancelHandler { [weak self] in
            guard let self else { return }
            close(self.watcherFD)
            self.watcherFD = -1
        }
        source.resume()
        directoryWatcher = source
    }

    /// (Re)opens a file-level watcher for each given note, replacing any existing one.
    /// Must be called after any write to a note's file (ours or external) since an atomic
    /// replace swaps the inode out from under the previously open fd.
    private func watchFiles(_ notesToWatch: [NoteMetadata]) {
        for note in notesToWatch {
            stopWatchingFile(id: note.id)
            let fd = open(note.fileURL.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .extend, .rename, .delete],
                queue: .global(qos: .utility)
            )
            source.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleExternalReload()
                }
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            fileWatchers[note.id] = source
        }
    }

    /// Cancels and forgets the per-file watcher for one note (its fd is closed by the cancel handler).
    private func stopWatchingFile(id: UUID) {
        fileWatchers.removeValue(forKey: id)?.cancel()
    }

    /// Cancels every per-file watcher, e.g. when switching notes directories.
    private func stopWatchingAllFiles() {
        for source in fileWatchers.values { source.cancel() }
        fileWatchers.removeAll()
    }

    /// Debounces ``reloadExternalChanges()`` by 1 s; every call restarts the timer, so a burst
    /// of file-system events (e.g. an iCloud sync or MCP-server write) results in one reload.
    func scheduleExternalReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            await self.reloadExternalChanges()
        }
    }

    /// Re-reads all note metadata from disk and applies the diff against ``notes``.
    ///
    /// Detects removed, added and changed notes (by ``NoteMetadata/modifiedAt``, filename, tags
    /// or bookmark flag — no bodies are read). Then: updates ``notes``, re-syncs per-file
    /// watchers, repairs navigation history/selection for removed notes, removes deleted notes
    /// from the index immediately, and schedules debounced indexing for added/changed notes.
    /// Skipped entirely while a rename is in progress or if loading fails.
    func reloadExternalChanges() async {
        guard !isRenaming else { return }
        guard let freshNotes = try? await fileService.loadAllNotesMetadata() else { return }

        let currentMap = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        let freshMap = Dictionary(freshNotes.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        let currentIDs = Set(currentMap.keys)
        let freshIDs = Set(freshMap.keys)

        let removedIDs = currentIDs.subtracting(freshIDs)
        let addedIDs = freshIDs.subtracting(currentIDs)
        // mtime changes on every write (body, tags, or bookmark — see FrontmatterParser/
        // FileService), so it's a correct proxy for "content changed" without reading the file.
        let changedNotes = freshNotes.filter { fresh in
            guard let current = currentMap[fresh.id] else { return false }
            return current.modifiedAt != fresh.modifiedAt
                || current.filename != fresh.filename
                || current.tags != fresh.tags
                || current.isBookmarked != fresh.isBookmarked
        }

        guard !removedIDs.isEmpty || !addedIDs.isEmpty || !changedNotes.isEmpty else { return }

        // Apply diff to in-memory notes array.
        for id in removedIDs {
            notes.removeAll { $0.id == id }
        }
        for note in changedNotes {
            if let idx = notes.firstIndex(where: { $0.id == note.id }) { notes[idx] = note }
        }
        for id in addedIDs {
            if let note = freshMap[id] { notes.append(note) }
        }
        sortNotes()

        // Re-sync file watchers: drop removed notes, (re)open changed/added ones since an
        // external atomic replace invalidates the previously open fd for that note.
        for id in removedIDs { stopWatchingFile(id: id) }
        let notesToWatch = changedNotes + addedIDs.compactMap { freshMap[$0] }
        if !notesToWatch.isEmpty { watchFiles(notesToWatch) }

        // Clean up navigation state for removed notes.
        for id in removedIDs {
            navHistory.removeAll { $0 == id }
        }
        if !removedIDs.isEmpty {
            navIndex = navHistory.isEmpty ? -1 : min(navIndex, navHistory.count - 1)
            updateNavState()
            if let sel = selectedNoteID, removedIDs.contains(sel) {
                isNavigating = true
                selectedNoteID = navIndex >= 0 ? navHistory[navIndex] : notes.first?.id
                isNavigating = false
            }
        }

        // Remove deleted notes from the index directly (fast, no ML inference).
        for id in removedIDs { await indexer.removeNote(id: id) }

        // Debounce indexing added/changed notes; unchanged notes are skipped by indexNoteIfChanged
        // once the debounce fires and hands them to enqueueNotes.
        let toIndex = addedIDs.compactMap { freshMap[$0] } + changedNotes
        if !toIndex.isEmpty {
            scheduleIndexing(for: toIndex)
        } else if !removedIDs.isEmpty {
            indexingState = .ready(count: await indexer.indexedCount())
        }
    }
}

/// A "Content" search hit: the note plus (if the match came from body text) the highlighted
/// context around it. `match` is `nil` when the note matched via a tag instead of its body.
///
/// Returned by ``NoteStore/searchNoteBodies(query:in:)`` and rendered by `SidebarView`'s
/// "Content" section via `NoteListItemView`.
struct BodySearchMatch: Identifiable {
    /// The matching note.
    let metadata: NoteMetadata
    /// Snippet around the body match, or `nil` for a tag-only match.
    let match: SnippetBuilder.Match?
    /// Same as the note's ID, so a note appears at most once per result list.
    var id: UUID { metadata.id }
}
