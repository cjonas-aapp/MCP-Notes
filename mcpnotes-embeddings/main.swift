// Entry point of the `mcpnotes-embeddings` XPC service (macOS-only), embedded in the app at
// `Contents/XPCServices/mcpnotes-embeddings.xpc`.
//
// Two listeners share one `ServiceDelegate` (and thus one loaded model):
// - the standard XPC service listener, reached by service name `mcpnotes-embeddings` — used by
//   the main app's `XPCNoteEmbedder` and as the MCP server's fallback;
// - a mach-service listener `group.mcp-notes.embeddings` — tried first by the MCP server's
//   `RAGSearcher`, since bundled XPC services are normally only reachable by name from within
//   their containing app, and the server is spawned by external MCP clients.
//
// The process runs until the last connection is invalidated, at which point `ServiceDelegate`
// calls `exit(0)` so the OS reclaims all CoreML/Metal memory.

import Foundation

/// Shared delegate for both listeners; owns the single `ModelState`.
let delegate = ServiceDelegate()

/// Listener for the bundled XPC service (service name `mcpnotes-embeddings`).
let serviceListener = NSXPCListener.service()
serviceListener.delegate = delegate
serviceListener.resume()

/// Listener for the app-group mach service `group.mcp-notes.embeddings`.
let machListener = NSXPCListener(machServiceName: "group.app.ackermann.mcp-notes.embeddings")
machListener.delegate = delegate
machListener.resume()

RunLoop.main.run()
