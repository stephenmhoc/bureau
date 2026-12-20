# CLI

`bureau`, the command-line client, built with swift-argument-parser for macOS and Linux. Empty until M1.

- **M1:** `bureau today`, `add`, `done`, `list` and `find`, each with `--json`.
- **M3:** `bureau mcp`, the local stdio MCP server agents run (`claude mcp add bureau -- bureau mcp`). It seals every call to the server and lists only the tools the key's permissions allow.
- **M4–M5:** `bureau note new`, `note edit` and `journal`.

The key comes from the Keychain on a Mac, or from `BUREAU_KEY` in a cloud environment. It's never written to a file in the repo or to Claude's config. See [ARCHITECTURE.md](../docs/ARCHITECTURE.md#agent-interfaces).
