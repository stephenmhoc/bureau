# CLI

`bureau`, the command-line client, built with swift-argument-parser. On a Mac it's a device of
yours. The Linux build, for cloud agents, only acts as an agent.

- **M1:** `bureau connect`, `status`, `today`, `list`, `add`, `done`, `find` and `disconnect`, each with `--json`.
- **M3:** `bureau mcp`, the local stdio MCP server agents run (`bureau setup` adds it). It seals every call to the server and lists only the tools the key's permissions allow.
- **M4–M5:** `bureau note list`, `show`, `new`, `edit` and `bureau journal`.

## How it works

The CLI is a device of its own. It keeps a replica (GRDB) in `~/Library/Application Support/Bureau CLI/<host>-<device>.sqlite`
and its connection (server, pinned key config, device token) in the Keychain, service
`com.merimerimeri.bureau.cli.connection`. Every command syncs first, with a 10 second timeout; offline, it warns on
stderr and uses the local copy. Writes sync again afterwards, and stay in the outbox for next time if that fails.
Every change is an op through `Library`, as in the apps.

```sh
cd CLI && swift build && swift test
.build/debug/bureau --help
```

## Commands

| Command | What it does |
|---|---|
| `bureau connect` | Connects as a device. Paste the setup link at the prompt, which doesn't echo it, or pipe it in: `pbpaste \| bureau connect`. The link comes from `scripts/deploy.sh new-token <device>`, e.g. `new-token cli-macbook`, which copies it to the clipboard. It's never taken as an argument, where the token would land in your shell history and `ps`; passing one is refused (exit 2). Checks it with a sync; a refused token saves nothing. |
| `bureau status` | Server host, device name, sync result, last sync, unsent changes. Never prints the token. |
| `bureau today` | Today, then This Evening, then agents' suggestions waiting. Also what `bureau` alone does. |
| `bureau list [name]` | `inbox` (default; its notes too), `today`, `upcoming`, `anytime`, `logbook`, `deadlines`, `repeating`, or a project or area by name (case-insensitive, or a unique prefix) or id. Several matches print the candidates and exit 1. `--limit N`; the Logbook shows 50 unless given. |
| `bureau add "<text>"` | Quick Entry text: `bureau add "Call the bank tomorrow 9am #Personal @errand !fri"`. `--notes`, `--list <project/area/inbox>`, `--when <date/anytime>`, `--deadline <day/none>` override what the text says; `--repeat "every 2 weeks on mon"` makes it come round; `--tag t` (repeatable) adds tags. Prints the new short id. |
| `bureau done <id or words>` | Completes one to-do: by id or short id, or by words that match exactly one open to-do. Several matches are listed and nothing changes (exit 1). |
| `bureau find <words>` | Full-text search, every word a prefix, open to-dos first. `--limit N` (50). |
| `bureau note list` | Notes, most recently edited first. `--list <project/area/folder>`, `--limit N` (50). |
| `bureau note show <id, title or words>` | A note's text. |
| `bureau note new "<title>"` | A new note, its text from `--body` or stdin; `--list <project/area/folder>`. |
| `bureau note edit <id, title or words>` | `--old` with `--new` (the old text must be in the note exactly once), `--append`, `--stdin` for the whole text, `--title`; with none, opens `$EDITOR`. Changes made elsewhere meanwhile are merged. |
| `bureau journal [id or title]` | The latest journal entry, or one of them. `--list` lists them. |
| `bureau nightly ["<note>"]` | Leaves Nightly a note for tonight, in place of any before it; alone, shows it; `--clear` takes it back. |
| `bureau setup claude-code` | Connects Claude Code: pastes the agent's key at a hidden prompt, checks it with the server, keeps it in the Keychain, adds the MCP server for every project and installs the skills. Run it again to repair it; Return keeps the key. Leaves a server called `bureau` that isn't this one, and skills you changed. |
| `bureau setup other` | The same for the key, then prints what Codex, Cursor, Gemini CLI and others need. `--remove <agent>` forgets one. |
| `bureau catch-up`, `start`, `ask`, `add-project`, `add-todos`, `tidy`, `images` | An agent's tools as commands. `find` and `done --note` do more as an agent too. A result that says only part was done exits 1. |
| `bureau tool [name] [json]` | Any of the tools `bureau mcp` serves; alone, lists them. |
| `bureau skills list`, `install`, `remove` | Bureau's skills for agents, in Claude Code's folder or `--folder`. |
| `bureau mcp [--agent <name>]` | The MCP server, on stdin and stdout, until stdin closes. |
| `bureau mcp key` | Saves an agent's key (pasted at the prompt or piped in, never an argument) after checking it with the server. `--remove` forgets it. |
| `bureau disconnect` | Removes the Keychain item and deletes the local copy. Refuses while changes are unsent, unless `--force`. |

## Agents

1. In the Mac app, Settings › Agents, set up the agent and copy its key.
2. `bureau setup claude-code`, or `bureau setup other`, and paste it.

`bureau mcp` acts as that agent: its changes carry its name and a session id, one to a process. Several agents each have a
key under their own name; `--agent <name>` says which. `bureau mcp key` still saves a single one for `bureau mcp` alone.
`BUREAU_KEY` overrides the saved keys unless `--agent` names one, and `BUREAU_SERVER` with `BUREAU_SERVER_KEY` (the key config, base64) the server. The
tools are listed in `docs/ARCHITECTURE.md`, "Agent interfaces".

**Other commands act as you**, except:

- With `--agent <name>`, or `BUREAU_KEY` set. If the key is wrong, the command fails.
- When an agent is running the command (Claude Code, Codex, Gemini CLI, Cursor and others say so in the environment). It gets
  its own key by its name, or the only one saved. If there's none, or no telling which, the command fails and says so.

Then `bureau` says on stderr which agent it's acting as, everything goes through the tools `bureau mcp` serves, and commands
that only you may use are refused. `BUREAU_SESSION` names the session, so what several commands did can be undone together.

This is a guard against accidents, **not a security boundary**. An agent that can run commands as you can also clear those
variables, or read what you can.

**On Linux** there's only the agent's side: `BUREAU_KEY`, `BUREAU_SERVER` and `BUREAU_SERVER_KEY` must all be set. See
`docs/RELEASING.md`, "The Linux CLI".

## Conventions

**Ids.** Shown short, as the last 8 hex digits (`2e3f4a5b`). Ids are UUIDv7, whose leading digits are a timestamp
shared by everything made in the same minute, so the tail is the part that differs. The full id, or any unique
tail of 4 or more digits, works anywhere an id does.

**Links.** In a note's text, `[Its title](bureau://show?id=<full id>)` goes to another note, or to a to-do, project or area.
The apps write the same, and `bureau mcp` tells agents of it; what an agent writes with a short id there is made whole. `--json` prints full ids.

**Output.** Readable text by default. `--json` prints stable, pretty, key-sorted JSON with full ids; every key is
always present (`null` when empty), except in what the agents' tools answer, which leave out what's empty and shorten ids. Errors go to stderr (what refused an agent goes to stdout, since it may name lists), and with `--json` also to stdout as
`{"error": {"code", "message"}}`. Ambiguous matches print `{"error": …, "candidates": [...]}`. Error messages
never contain to-do content; matches and lists go only to stdout.

**Exit codes.** 0 ok, 1 error (including not found and ambiguous), 2 usage, 3 not connected or refused by the server.

**For tests.** `BUREAU_CLI_KEYCHAIN_SERVICE` (or the hidden `--keychain-service`) picks another Keychain item,
`BUREAU_CLI_DATA_DIR` another data directory, and `BUREAU_CLI_SYNC_TIMEOUT` the sync timeout in seconds. To try it
against the test server, build a setup link from `.dev/testenv.env` and pipe it in:
`printf 'bureau://connect?u=%s&k=%s&t=%s&d=testenv' "$BUREAU_TEST_URL" <BUREAU_TEST_KEY_CONFIG as base64url> "$BUREAU_TEST_DEVICE_TOKEN" | bureau connect`.

**Keychain.** A `swift build` CLI is ad-hoc signed, so it can't have a keychain access group and its item lives in the
login keychain. Reads never show a dialog: the item trusts the exact binary that made it, so if macOS would have to
ask after a rebuild, the command fails at once, saying so, instead of waiting on a dialog nobody may see. Allow the
new build on the item in Keychain Access, or delete the item there and run `bureau connect` again. The released CLI,
inside Bureau.app, is Developer ID signed with its own access group and uses the data protection keychain, so it
never asks; install it with a symlink (see `docs/RELEASING.md`, "The CLI and the Keychain").
