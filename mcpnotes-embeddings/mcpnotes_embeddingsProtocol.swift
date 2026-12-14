import Foundation

/// The Objective-C XPC interface this service exports to its clients.
///
/// Implemented by `EmbeddingServiceImpl` and called by the main app's `XPCNoteEmbedder` and the
/// MCP server's `RAGSearcher`.
///
/// - Important: `NSXPCConnection` requires an `@objc` protocol and there is no shared framework,
///   so this protocol is duplicated verbatim in three places — this file,
///   `mcpnotes-app/NoteIndexer/EmbeddingXPCProtocol.swift` and
///   `mcpnotes-server/EmbeddingXPCProtocol.swift`. All three must stay in sync.
@objc protocol EmbeddingXPCProtocol {
    /// Computes a sentence embedding for `text`.
    ///
    /// - Parameters:
    ///   - text: Text to embed, including its e5 prefix (`"passage: "` or `"query: "`);
    ///     truncated to 512 tokens.
    ///   - reply: Called exactly once with the raw bytes of an L2-normalized 384-dim `[Float]`
    ///     vector, or `nil` if model loading or inference failed.
    func embed(text: String, reply: @escaping (Data?) -> Void)
}
