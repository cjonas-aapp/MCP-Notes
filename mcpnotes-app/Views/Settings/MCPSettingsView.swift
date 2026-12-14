import SwiftUI

/// The "MCP" tab of ``SettingsView``: generates a copy-pasteable setup snippet that registers the
/// bundled `mcpnotes-server` executable with an external MCP client.
///
/// The app never launches the server itself — the MCP client spawns it and talks to it over
/// stdio. The snippet therefore contains two values computed at runtime:
/// - the absolute path to `Contents/MacOS/mcpnotes-server` inside the running app bundle, and
/// - the current notes folder (``FileService/notesDirectoryURL``), passed as the
///   `MCPNOTES_DIR` environment variable so the server reads/writes the same notes as the app.
///
/// The snippet format depends on the selected ``MCPClient`` (JSON, TOML, a terminal command, or
/// plain form-field values). Both paths typically contain spaces (`MCP Notes.app`, iCloud's
/// `Mobile Documents`), so they are never interpolated raw into machine-parsed formats: shell
/// commands use `shellQuoted(_:)` and JSON/TOML values use `stringLiteral(_:)`.
/// Because the server path is tied to the app's current location, the snippet must be
/// regenerated if the app is moved or reinstalled.
///
/// **macOS-only**.
struct MCPSettingsView: View {
    /// Drives the transient "Copied" confirmation on the copy button (reset after 2 s).
    @State private var copied = false
    /// The client whose snippet and instructions are shown.
    @State private var selectedClient: MCPClient = .claudeDesktop

    var body: some View {
        Form {
            Section {
                Picker("Client", selection: $selectedClient) {
                    ForEach(MCPClient.allCases) { client in
                        Text(client.displayName).tag(client)
                    }
                }
            } header: {
                Text("MCP Client")
            }

            Section {
                Text(selectedClient.instructions)
                    .font(.callout)
                Text(snippet)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(6)
                    .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                HStack(alignment: .top) {
                    Text("The path above reflects the current app location and must be updated if you reinstall or move the app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        copySnippet()
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .animation(.easeInOut(duration: 0.2), value: copied)
                }
            } header: {
                Text("Setup")
            }
        }
        .formStyle(.grouped)
    }

    /// Replaces the general pasteboard's contents with ``snippet`` and shows "Copied" for 2 seconds.
    private func copySnippet() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    /// Absolute path of the `mcpnotes-server` executable embedded in the running app bundle
    /// (copied there by the "Copy Server Executable" build phase). Unquoted; usually contains spaces.
    private var serverPath: String {
        Bundle.main.bundlePath + "/Contents/MacOS/mcpnotes-server"
    }

    /// The notes folder currently used by the app, passed to the server as `MCPNOTES_DIR`. Unquoted.
    private var notesPath: String {
        FileService.notesDirectoryURL.path(percentEncoded: false)
    }

    /// Wraps a value in single quotes so paths with spaces (e.g. "MCP Notes.app") survive the shell as one argument.
    ///
    /// Embedded single quotes are escaped with the POSIX `'\''` idiom (close, escaped quote, reopen).
    /// - Parameter value: Raw path or argument.
    /// - Returns: A single shell word safe to paste into `zsh`/`bash`.
    private func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Double-quoted string literal valid in both JSON and TOML basic strings (escapes backslash and quote).
    /// - Parameter value: Raw path.
    /// - Returns: The value including surrounding double quotes.
    private func stringLiteral(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"" + escaped + "\""
    }

    /// The setup text for ``selectedClient``:
    /// - ``MCPClient/claudeDesktop``: JSON `mcpServers.mcpnotes` entry for `claude_desktop_config.json`.
    /// - ``MCPClient/claudeCode``: `claude mcp add -s user …` terminal command (user scope).
    /// - ``MCPClient/chatGPTDesktop``: TOML `[mcp_servers.mcpnotes]` table for `~/.codex/config.toml`.
    /// - ``MCPClient/codex``: `codex mcp add …` terminal command (writes the same TOML file).
    /// - ``MCPClient/openCode``: JSON for `opencode.json`, server keyed directly under `mcp`.
    /// - ``MCPClient/lmStudio``: human-readable field values for LM Studio's "Add Custom MCP" form;
    ///   paths are shown raw since they are pasted into individual text fields, not parsed.
    private var snippet: String {
        switch selectedClient {
        case .claudeDesktop:
            return """
            {
              "mcpServers": {
                "mcpnotes": {
                  "command": \(stringLiteral(serverPath)),
                  "env": {
                    "MCPNOTES_DIR": \(stringLiteral(notesPath))
                  }
                }
              }
            }
            """
        case .claudeCode:
            return "claude mcp add -s user mcpnotes --env MCPNOTES_DIR=\(shellQuoted(notesPath)) -- \(shellQuoted(serverPath))"
        case .chatGPTDesktop:
            return """
            [mcp_servers.mcpnotes]
            command = \(stringLiteral(serverPath))

            [mcp_servers.mcpnotes.env]
            MCPNOTES_DIR = \(stringLiteral(notesPath))
            """
        case .codex:
            return "codex mcp add mcpnotes --env MCPNOTES_DIR=\(shellQuoted(notesPath)) -- \(shellQuoted(serverPath))"
        case .lmStudio:
            return """
            Name: mcpnotes
            Description: Notes from MCP Notes app: search, read, create and update notes
            Connection: On this computer
            Command: \(serverPath)
            Environment variable name: MCPNOTES_DIR
            Environment variable value: \(notesPath)
            """
        case .openCode:
            return """
            {
              "$schema": "https://opencode.ai/config.json",
              "mcp": {
                "mcpnotes": {
                  "type": "local",
                  "command": [\(stringLiteral(serverPath))],
                  "enabled": true,
                  "environment": {
                    "MCPNOTES_DIR": \(stringLiteral(notesPath))
                  }
                }
              }
            }
            """
        }
    }
}

/// An external MCP client that ``MCPSettingsView`` can generate a setup snippet for.
///
/// Each case determines the snippet format (see ``MCPSettingsView``) and the accompanying
/// ``instructions`` text. Declaration order is the order shown in the client picker.
enum MCPClient: CaseIterable, Identifiable {
    /// Claude Desktop — JSON entry in `~/Library/Application Support/Claude/claude_desktop_config.json`.
    case claudeDesktop
    /// Claude Code CLI — `claude mcp add -s user` terminal command.
    case claudeCode
    /// ChatGPT Desktop — TOML in `~/.codex/config.toml`, the config it shares with Codex.
    case chatGPTDesktop
    /// OpenAI Codex CLI — `codex mcp add` terminal command.
    case codex
    /// OpenCode — JSON in `opencode.json` (project) or `~/.config/opencode/opencode.json` (global).
    case openCode
    /// LM Studio — values for the "Add Custom MCP" form in its Program tab.
    case lmStudio

    /// The case itself, for `ForEach`/`Picker` identity.
    var id: Self { self }

    /// Product name shown in the client picker.
    var displayName: String {
        switch self {
        case .claudeDesktop: "Claude Desktop"
        case .claudeCode: "Claude Code"
        case .chatGPTDesktop: "ChatGPT Desktop"
        case .codex: "Codex"
        case .openCode: "OpenCode"
        case .lmStudio: "LM Studio"
        }
    }

    /// User-facing explanation of where to put the snippet (config file path or terminal) and
    /// whether the client needs a restart.
    var instructions: String {
        switch self {
        case .claudeDesktop:
            "Add the \"mcpnotes\" entry to the \"mcpServers\" object in your Claude Desktop config file (keep any servers already there; create the file if it doesn't exist), then restart Claude Desktop:\n~/Library/Application Support/Claude/claude_desktop_config.json"
        case .claudeCode:
            "Run this command in your terminal to register the server for all projects (user scope):"
        case .chatGPTDesktop:
            "ChatGPT Desktop shares its MCP configuration with Codex. Add this to ~/.codex/config.toml (or pick Codex above for an equivalent terminal command), then restart ChatGPT Desktop:"
        case .codex:
            "Run this command in your terminal to register the server. It writes to ~/.codex/config.toml, which ChatGPT Desktop and the IDE extension share:"
        case .openCode:
            "Add this to opencode.json (project) or ~/.config/opencode/opencode.json (global):"
        case .lmStudio:
            "In LM Studio open the Program tab (right sidebar) → Install → Add Custom MCP and fill in these fields. Open \"Show advanced options\" for the environment variable and leave Arguments and Working directory empty (delete the empty argument row). Use a model with tool-calling support:"
        }
    }
}
