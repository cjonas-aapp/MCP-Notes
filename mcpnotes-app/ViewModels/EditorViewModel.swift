import CryptoKit
import Foundation
import Observation

/// Manages the transient editing state for a single note, including
/// debounced autosave to avoid writing on every keystroke.
///
/// ViewModel layer. One instance per `NoteEditorView`, held in `@State`; because the editor
/// view's identity is `.id(note.id)`, switching notes tears down the view *and* this view model,
/// releasing the previous note's body. The view model has no reference to ``NoteStore`` — the
/// view wires ``onSave`` to ``NoteStore/updateNote(_:)`` (looking the note up fresh by ID at save
/// time so a concurrent rename is respected). Implicitly `@MainActor` (app-target default).
///
/// Dirty tracking compares an MD5 digest of the current ``body`` + ``tags`` against the digest
/// captured at load / last save, so typing and then undoing back to the saved text does not
/// trigger a write. The 1 s autosave debounce here is independent of — and much shorter than —
/// ``NoteStore``'s 300 s indexing debounce.
@Observable
public final class EditorViewModel {
    /// Current Markdown body in the editor (without frontmatter).
    public var body: String = ""
    /// Current tags in the editor.
    public var tags: [String] = []
    /// ID of the loaded note; `nil` until ``load(note:)`` is called.
    public private(set) var noteID: UUID?

    /// Persistence callback invoked by autosave with the current body and tags.
    ///
    /// Set by `NoteEditorView`; the view model itself never touches disk.
    public var onSave: ((_ body: String, _ tags: [String]) -> Void)?

    /// Pending debounced save; cancelled/replaced by every ``scheduleAutosave()``.
    private var autosaveTask: Task<Void, Never>?
    /// MD5 of body + tags as last loaded or saved — the baseline for ``isDirty``.
    private var _loadedHash: Insecure.MD5Digest?

    /// True when `body`/`tags` have local changes not yet handed off to `onSave`.
    public var isDirty: Bool {
        contentHash(body: body, tags: tags) != _loadedHash
    }

    /// Creates an empty view model; call ``load(note:)`` once the note's body has been read.
    public init() {}

    /// MD5 digest of the body followed by each tag (used only for change detection, not security).
    private func contentHash(body: String, tags: [String]) -> Insecure.MD5Digest {
        var hasher = Insecure.MD5()
        hasher.update(data: Data(body.utf8))
        for tag in tags { hasher.update(data: Data(tag.utf8)) }
        return hasher.finalize()
    }

    /// Loads a note into the editor, resetting any pending autosave.
    ///
    /// The loaded content becomes the clean baseline, so ``isDirty`` is `false` afterwards.
    /// A pending save for previously loaded content is discarded, not flushed.
    ///
    /// - Parameter note: The fully loaded note (with body).
    public func load(note: Note) {
        autosaveTask?.cancel()
        noteID = note.id
        body = note.body
        tags = note.tags
        _loadedHash = contentHash(body: note.body, tags: note.tags)
    }

    /// Resets the autosave timer. Call this whenever `body` or `tags` change.
    ///
    /// If content is dirty, ``onSave`` fires after 1 s without further calls, and the saved
    /// content becomes the new clean baseline. If content is not dirty, any pending save is
    /// simply cancelled.
    public func scheduleAutosave() {
        autosaveTask?.cancel()
        guard isDirty else { return }
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            onSave?(body, tags)
            _loadedHash = contentHash(body: body, tags: tags)
        }
    }

    /// Flushes any pending autosave immediately (e.g., on view disappear).
    ///
    /// Calls ``onSave`` synchronously if the content is dirty; otherwise does nothing.
    public func flushAutosave() {
        autosaveTask?.cancel()
        autosaveTask = nil
        guard isDirty else { return }
        onSave?(body, tags)
        _loadedHash = contentHash(body: body, tags: tags)
    }

    /// Cancels any pending autosave without saving (e.g., before deletion).
    ///
    /// Unsaved changes remain in ``body``/``tags`` and ``isDirty`` stays `true`.
    public func cancelAutosave() {
        autosaveTask?.cancel()
        autosaveTask = nil
    }
}
