import SwiftUI

/// The "Storage" tab of ``SettingsView``: shows and changes where notes are stored.
///
/// Displays the resolved ``FileService/notesDirectoryURL`` (iCloud Drive container by default,
/// a user-chosen folder when one is set, Application Support as fallback), lets the user pick a
/// custom folder via `NSOpenPanel` (persisted as a security-scoped bookmark by
/// ``FileService/setCustomNotesDirectory(_:)``), reset to the default location, or reveal the
/// folder in Finder. After any change it calls ``NoteStore/switchDirectory()`` so the store
/// reloads notes and file watchers from the new location. The "iCloud Sync" section is
/// informational only.
///
/// **macOS-only**.
struct StorageSettingsView: View {
    /// Reloaded via ``NoteStore/switchDirectory()`` after the folder changes.
    @Environment(NoteStore.self) private var store
    /// Displayed notes-folder path; refreshed locally after choosing/resetting the folder.
    @State private var notesPath = FileService.notesDirectoryURL.path(percentEncoded: false)
    /// Whether a custom folder is configured; controls "Reset to Default" and the sync message.
    @State private var isCustomDirectory = FileService.customNotesDirectoryURL != nil

    var body: some View {
        Form {
            Section("Notes Folder") {
                Text(notesPath)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)

                HStack {
                    Button("Change Folder…") { chooseFolder() }
                    if isCustomDirectory {
                        Button("Reset to Default", role: .destructive) { resetToDefault() }
                    }
                }

                Button("Reveal in Finder") {
                    NSWorkspace.shared.open(FileService.notesDirectoryURL)
                }
            }

            Section("iCloud Sync") {
                if isCustomDirectory {
                    Label("Custom folder — sync depends on the chosen location.", systemImage: "folder")
                        .foregroundStyle(.secondary)
                } else {
                    Label("Sync is managed automatically by iCloud.", systemImage: "checkmark.icloud")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    /// Presents a modal directory picker and, on confirmation, stores the folder as the custom
    /// notes directory and switches the store to it.
    ///
    /// Errors from ``FileService/setCustomNotesDirectory(_:)`` are currently swallowed silently.
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = String(localized: "Choose a folder to store your notes")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try FileService.setCustomNotesDirectory(url)
            notesPath = url.path(percentEncoded: false)
            isCustomDirectory = true
            Task { await store.switchDirectory() }
        } catch {
            // TODO: surface error to user
        }
    }

    /// Removes the custom-folder bookmark, falls back to the default notes directory and
    /// switches the store to it.
    private func resetToDefault() {
        FileService.clearCustomNotesDirectory()
        notesPath = FileService.notesDirectoryURL.path(percentEncoded: false)
        isCustomDirectory = false
        Task { await store.switchDirectory() }
    }
}
