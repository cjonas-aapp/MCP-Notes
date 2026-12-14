import Foundation

/// The Objective-C XPC interface exported by the `mcpnotes-embeddings` XPC service, used by
/// ``RAGSearcher`` to embed `rag_search` queries.
///
/// - Important: `NSXPCConnection` requires an `@objc` protocol and the server has no shared
///   framework with the app, so this protocol is duplicated verbatim in three places — this
///   file, `mcpnotes-app/NoteIndexer/EmbeddingXPCProtocol.swift` and
///   `mcpnotes-embeddings/mcpnotes_embeddingsProtocol.swift`. All three must stay in sync.
@objc protocol EmbeddingXPCProtocol {
    /// Computes a sentence embedding for `text` in the service process.
    ///
    /// - Parameters:
    ///   - text: Text to embed, including its e5 prefix (`"query: "` for searches).
    ///   - reply: Called exactly once with the raw bytes of an L2-normalized 384-dim `[Float]`
    ///     vector, or `nil` if model loading or inference failed.
    func embed(text: String, reply: @escaping (Data?) -> Void)
}

/// Errors raised while talking to the embeddings XPC service.
enum EmbeddingError: Error {
    /// The remote proxy could not be cast to ``EmbeddingXPCProtocol``, or the service replied `nil`.
    case xpcFailed
}
