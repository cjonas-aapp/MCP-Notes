import SwiftUI

/// Root of the app's Settings window (SwiftUI `Settings` scene, opened with ⌘,).
///
/// A fixed-size (480 × 360 pt) `TabView` with four tabs: ``RAGSettingsView`` (semantic search
/// toggle and indexer status), ``MCPSettingsView`` (MCP client setup snippets),
/// ``StorageSettingsView`` (notes folder and iCloud status) and ``ImportSettingsView``
/// (Markdown folder and Apple Notes import). Child tabs that need ``NoteStore`` read it from the
/// environment injected by the scene.
///
/// **macOS-only**: all of `Views/Settings/` is excluded from the iOS build via a platform filter
/// in `project.pbxproj`; iOS has no Settings UI.
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("RAG", systemImage: "brain") {
                RAGSettingsView()
            }
            Tab("MCP", systemImage: "terminal") {
                MCPSettingsView()
            }
            Tab("Storage", systemImage: "externaldrive.badge.icloud") {
                StorageSettingsView()
            }
            Tab("Import", systemImage: "square.and.arrow.down") {
                ImportSettingsView()
            }
        }
        .frame(width: 480, height: 360)
    }
}
