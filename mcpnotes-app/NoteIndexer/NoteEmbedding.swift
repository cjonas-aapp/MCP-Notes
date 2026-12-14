import Foundation

/// Abstraction over the text-embedding backend used by ``NoteIndexer``.
///
/// Injected into ``NoteIndexer/init(storageDirectory:embedder:)`` so the indexer can be tested
/// without ML. Conformances: ``XPCNoteEmbedder`` (production default, delegates to the
/// `mcpnotes-embeddings` XPC service running multilingual-e5-small) and `MockNoteEmbedder`
/// (test target; deterministic hash-based unit vectors).
///
/// **macOS-only** (platform-filtered out of the iOS build).
protocol NoteEmbedding: Sendable {
    /// Returns an embedding vector for `text`.
    ///
    /// Callers apply the e5 `"passage: "` / `"query: "` prefixes themselves; the embedder embeds
    /// the string as given.
    ///
    /// - Parameter text: The text to embed.
    /// - Returns: An L2-normalized vector whose dimension must match ``NoteIndexer``'s vector
    ///   index (384 for multilingual-e5-small).
    /// - Throws: Any backend error (e.g. ``EmbeddingError/xpcFailed`` or an XPC connection error).
    func embed(_ text: String) async throws -> [Float]
}
