# MCP Server

← [Documentation index](README.md)

MCP Notes ships an [MCP](https://modelcontextprotocol.io) server, so AI tools such as Claude can read, search and edit your notes.

## How it works

- `mcpnotes-server` is a command-line program inside the app bundle: `MCP Notes.app/Contents/MacOS/mcpnotes-server`.
- The app never starts it. **The MCP client starts it** (Claude Desktop, Claude Code, ChatGPT Desktop, Codex, OpenCode) and talks to it over stdin/stdout (stdio transport).
- It reads and writes the **same notes folder** as the app. The app notices its changes through the directory watcher (see [Notes & Storage](storage-and-sync.md#changes-from-outside-the-app)).
- The folder comes from the `MCPNOTES_DIR` environment variable. Without it, the server looks in iCloud and then in the app's sandbox container.
- For `rag_search` it embeds the query itself through the same [embeddings XPC service](search-and-rag.md#embeddings-xpc-service) and reads the app's index.
- It doesn't depend on the app target; it has its own copies of `Note` and `FrontmatterParser`.

## Tools

| Tool | What it does |
|---|---|
| `list_notes` | All notes, with file name and uid |
| `list_notes_by_tag` | Notes with a given tag |
| `list_tags` | All tags, with the number of notes per tag |
| `find_note` | Find notes by file name (title) |
| `search_notes` | Keyword search in file name, body and tags |
| `get_note` | Full note by uid. Embedded images come back as image blocks (downscaled if large). |
| `update_note` | Replace a note's body; the frontmatter is kept |
| `create_note` | New note with title, optional tags and body; returns the uid |
| `get_note_links` | Outgoing wikilinks and incoming backlinks of a note |
| `rag_search` | Hybrid semantic + BM25 search (needs RAG enabled in the app) |

## Setup

Open **Settings → MCP** in the app, choose your client, and copy the generated snippet. It already contains the right server path and notes folder.

For Claude Code, the snippet is a terminal command like this:

```bash
claude mcp add -s user mcpnotes --env MCPNOTES_DIR='<notes folder>' -- '/Applications/MCP Notes.app/Contents/MacOS/mcpnotes-server'
```
Registers the server with Claude Code:
- `-s user` makes it available in all your projects, not just the current folder.
- `mcpnotes` is the name the server gets in Claude Code.
- `--env MCPNOTES_DIR=…` tells the server where your notes are.
- Everything after `--` is the program to start. The single quotes are needed because the path contains spaces.

```bash
codex mcp add mcpnotes --env MCPNOTES_DIR='<notes folder>' -- '/Applications/MCP Notes.app/Contents/MacOS/mcpnotes-server'
```
The same for the Codex CLI.

The other clients use config files instead of a command:

| Client | Config file |
|---|---|
| Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` (entry under `mcpServers`) |
| ChatGPT Desktop / Codex | `~/.codex/config.toml` (section `[mcp_servers.mcpnotes]`) |
| OpenCode | `opencode.json` (entry under `mcp`) |

Restart the client after changing its config.

## Development notes

- Server code: `mcpnotes-server/` (`MCPNotesServer.swift` starts it, `NotesToolHandler.swift` defines and handles the tools, `NotesService.swift` does file access, `RAGSearcher.swift` does semantic search).
- Tests: the `mcpnotes-serverTests` scheme (see [Testing](testing.md)).
- In `MCPSettingsView`, paths go through `shellQuoted(_:)` (for commands) or `stringLiteral(_:)` (for JSON/TOML), because they contain spaces. Never insert paths raw.
