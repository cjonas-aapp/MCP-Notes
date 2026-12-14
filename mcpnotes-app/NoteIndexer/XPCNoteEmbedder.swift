import Foundation

/// Production ``NoteEmbedding`` that computes embeddings in the `mcpnotes-embeddings` XPC
/// service (multilingual-e5-small, 384-dim).
///
/// Created by ``NoteIndexer`` as its default embedder. The `NSXPCConnection` to the service
/// (looked up by service name `mcpnotes-embeddings` inside `Contents/XPCServices/`) is opened
/// lazily on the first ``embed(_:)`` call. After 60 s without further calls the connection is
/// invalidated; the service then calls `exit(0)` once it has no connections left, so the OS
/// reclaims all CoreML/Metal memory (~450 MB). The next call reconnects and the model reloads
/// from the CoreML cache.
///
/// A Swift `actor`, so connection state is serialized. **macOS-only** (platform-filtered out of
/// the iOS build).
actor XPCNoteEmbedder: NoteEmbedding {

    /// The live connection, or `nil` when closed/invalidated (reopened on demand).
    private var xpcConnection: NSXPCConnection?
    /// The pending 60 s idle-close timer; cancelled when a new embed call starts.
    private var connectionIdleTask: Task<Void, Never>?

    /// Embeds `text` via the XPC service.
    ///
    /// Cancels the idle timer for the duration of the call and re-arms it (60 s) afterwards.
    ///
    /// - Parameter text: Text including its e5 prefix (`"passage: "` / `"query: "`).
    /// - Returns: The L2-normalized embedding decoded from the service's raw `Float` bytes.
    /// - Throws: The XPC connection error if the remote call fails, or
    ///   ``EmbeddingError/xpcFailed`` if the proxy cast fails or the service replies `nil`.
    func embed(_ text: String) async throws -> [Float] {
        let conn = activeXPCConnection()
        connectionIdleTask?.cancel()
        connectionIdleTask = nil
        defer { scheduleConnectionClose() }
        return try await withCheckedThrowingContinuation { cont in
            let rawProxy = conn.remoteObjectProxyWithErrorHandler { error in
                cont.resume(throwing: error)
            }
            guard let proxy = rawProxy as? any EmbeddingXPCProtocol else {
                cont.resume(throwing: EmbeddingError.xpcFailed)
                return
            }
            proxy.embed(text: text) { data in
                guard let data else {
                    cont.resume(throwing: EmbeddingError.xpcFailed)
                    return
                }
                let floats = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                cont.resume(returning: floats)
            }
        }
    }

    /// Returns the existing connection or creates, configures and resumes a new one.
    private func activeXPCConnection() -> NSXPCConnection {
        if let conn = xpcConnection { return conn }
        let conn = NSXPCConnection(serviceName: "mcpnotes-embeddings")
        conn.remoteObjectInterface = NSXPCInterface(with: EmbeddingXPCProtocol.self)
        conn.invalidationHandler = { [weak self] in
            Task { [weak self] in await self?.handleXPCInvalidated() }
        }
        conn.resume()
        xpcConnection = conn
        return conn
    }

    /// Drops the connection and idle timer after the connection is invalidated (idle close,
    /// service crash or exit), so the next call reconnects.
    private func handleXPCInvalidated() {
        xpcConnection = nil
        connectionIdleTask?.cancel()
        connectionIdleTask = nil
    }

    /// Restarts the 60 s idle timer; when it fires, the connection is invalidated, which lets
    /// the service process exit and free the model's memory.
    private func scheduleConnectionClose() {
        connectionIdleTask?.cancel()
        connectionIdleTask = Task {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            xpcConnection?.invalidate()
            xpcConnection = nil
        }
    }
}
