import Foundation

/// The Objective-C XPC interface exposed by the `mcpnotes-embeddings` XPC service.
///
/// The app-side ``XPCNoteEmbedder`` builds an `NSXPCInterface` from this protocol to obtain a
/// remote proxy into the embeddings service process.
///
/// **macOS-only** (platform-filtered out of the iOS build).
///
/// - Important: `NSXPCConnection` requires an `@objc` protocol and there is no shared framework,
///   so this protocol is duplicated verbatim in three places — the service
///   (`mcpnotes-embeddings/mcpnotes_embeddingsProtocol.swift`), this file, and
///   `mcpnotes-server/EmbeddingXPCProtocol.swift`. All three must stay in sync, or the XPC
///   message signature will no longer match.
@objc protocol EmbeddingXPCProtocol {
    /// Computes a sentence embedding for `text` in the service process.
    ///
    /// - Parameters:
    ///   - text: The text to embed (tokenized and truncated to 512 tokens by the service).
    ///   - reply: Called exactly once with the raw bytes of an L2-normalized `[Float]` vector
    ///     (384 dimensions for multilingual-e5-small), or `nil` if model loading or inference failed.
    func embed(text: String, reply: @escaping (Data?) -> Void)
}

/// Errors raised while talking to the embeddings XPC service.
enum EmbeddingError: Error {
    /// The remote proxy could not be cast to ``EmbeddingXPCProtocol``, or the service replied `nil`.
    case xpcFailed
}
