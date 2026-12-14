import CoreML
import Embeddings
import Foundation

/// `NSXPCListenerDelegate` shared by the service and mach-service listeners.
///
/// Created once in `main.swift`. Every accepted connection exports an ``EmbeddingServiceImpl``
/// backed by the same ``ModelState``, so the model is loaded at most once per process.
///
/// **Lifetime.** Counts active connections; when the last one is invalidated (the app's
/// `XPCNoteEmbedder` or the server's `RAGSearcher` closes it after 60 s of idle, or the client
/// dies) the process calls `exit(0)`, so the OS fully reclaims the CoreML/Metal memory
/// (~450 MB). The next client connection relaunches the service on demand.
///
/// Part of the macOS-only `mcpnotes-embeddings` XPC service target.
final class ServiceDelegate: NSObject, NSXPCListenerDelegate {
    /// The single model holder shared by all connections.
    private let sharedState = ModelState()
    /// Number of accepted, not-yet-invalidated connections; guarded by ``lock``.
    private var activeConnections = 0
    /// Protects ``activeConnections`` (invalidation handlers run on arbitrary XPC queues).
    private let lock = NSLock()

    /// Accepts every connection, exports ``EmbeddingXPCProtocol`` and installs an invalidation
    /// handler that exits the process when no connections remain.
    ///
    /// - Returns: Always `true`.
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        lock.withLock { activeConnections += 1 }
        newConnection.exportedInterface = NSXPCInterface(with: EmbeddingXPCProtocol.self)
        newConnection.exportedObject = EmbeddingServiceImpl(state: sharedState)
        newConnection.invalidationHandler = { [weak self] in
            guard let self else { exit(0); return }
            let remaining = self.lock.withLock { () -> Int in
                self.activeConnections -= 1
                return self.activeConnections
            }
            if remaining == 0 { exit(0) }
        }
        newConnection.resume()
        return true
    }
}

/// The object exported over each XPC connection, implementing ``EmbeddingXPCProtocol``.
///
/// A thin bridge from the callback-based XPC API to the async ``ModelState``.
final class EmbeddingServiceImpl: NSObject, EmbeddingXPCProtocol {
    private let state: ModelState

    /// - Parameter state: The process-wide model holder.
    init(state: ModelState) {
        self.state = state
    }

    /// Embeds `text` on a new task and calls `reply` with the vector bytes, or `nil` on failure.
    func embed(text: String, reply: @escaping (Data?) -> Void) {
        Task {
            let data = await state.embed(text: text)
            reply(data)
        }
    }
}

/// Lazily loads and runs the multilingual-e5-small (XLM-RoBERTa) model via the `Embeddings`
/// package.
///
/// The model is downloaded from the Hugging Face Hub on first use and then served from the
/// local CoreML cache. An actor so concurrent first calls share one load task.
actor ModelState {
    /// Hugging Face model identifier.
    private static let modelID = "intfloat/multilingual-e5-small"
    /// The loaded model and tokenizer, once available.
    private var bundle: XLMRoberta.ModelBundle?
    /// In-flight load, shared by concurrent callers; cleared on completion or failure.
    private var loadTask: Task<XLMRoberta.ModelBundle, Error>?

    /// Tokenizes (max 512 tokens), runs the model, mean-pools the sequence output and
    /// L2-normalizes the result.
    ///
    /// No e5 prefix is added here; callers include `"passage: "` / `"query: "`.
    ///
    /// - Parameter text: The text to embed.
    /// - Returns: The raw bytes of a 384-dim `[Float]` vector, or `nil` if loading or inference
    ///   failed (errors are not propagated over XPC).
    func embed(text: String) async -> Data? {
        do {
            let b = try await loadedBundle()
            let tokens = try b.tokenizer.tokenizeText(text, maxLength: 512)
            let seqLen = tokens.count
            let inputIds = MLTensor(shape: [1, seqLen], scalars: tokens)
            let attentionMask = MLTensor(ones: [1, seqLen], scalarType: Float32.self)
            let output = b.model(inputIds: inputIds, attentionMask: attentionMask)
            let pooled = output.sequenceOutput.mean(alongAxes: 1, keepRank: false)
            var vector = await pooled.cast(to: Float.self).shapedArray(of: Float.self).scalars
            let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
            if norm > 0 { vector = vector.map { $0 / norm } }
            return vector.withUnsafeBytes { Data($0) }
        } catch {
            return nil
        }
    }

    /// Returns the loaded model bundle, loading it once if needed.
    ///
    /// - Throws: Download or model-loading errors; a failed load is not cached, so the next call retries.
    private func loadedBundle() async throws -> XLMRoberta.ModelBundle {
        if let b = bundle { return b }
        if let t = loadTask { return try await t.value }
        let t = Task { try await XLMRoberta.loadModelBundle(from: Self.modelID) }
        loadTask = t
        do {
            let b = try await t.value
            bundle = b
            loadTask = nil
            return b
        } catch {
            loadTask = nil
            throw error
        }
    }
}
