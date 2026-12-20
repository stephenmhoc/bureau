# CLI

`bureau`, the command-line client, built with swift-argument-parser. M1 is Mac only: it reads and writes through
BureauKit, which is Apple-only. Linux and cloud agents (with `BUREAU_KEY` agent keys) come with M3.

- **M1:** `bureau connect`, `status`, `today`, `list`, `add`, `done`, `find` and `disconnect`, each with `--json`.
- **M3:** `bureau mcp`, the local stdio MCP server agents run (`claude mcp add bureau -- bureau mcp`). It seals every call to the server and lists only the tools the key's permissions allow.
- **M4–M5:** `bureau note new`, `note edit` and `journal`.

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
| `bureau connect <setup-link>` | Connects as a device. The link comes from `scripts/deploy.sh new-token <device>`, e.g. `new-token cli-macbook`. Checks it with a sync; a refused token saves nothing. |
| `bureau status` | Server host, device name, sync result, last sync, unsent changes. Never prints the token. |
| `bureau today` | Today, then This Evening, then agents' suggestions waiting. Also what `bureau` alone does. |
| `bureau list [name]` | `inbox` (default), `today`, `upcoming`, `anytime`, `someday`, `logbook`, or a project or area by name (case-insensitive, or a unique prefix) or id. Several matches print the candidates and exit 1. `--limit N`; the Logbook shows 50 unless given. |
| `bureau add "<text>"` | Quick Entry text: `bureau add "Call the bank tomorrow 9am #Personal @errand !fri"`. `--notes`, `--list <project/area/inbox>`, `--when <date/anytime>`, `--deadline <day/none>` override what the text says; `--tag t` (repeatable) adds tags. Prints the new short id. |
| `bureau done <id or words>` | Completes one to-do: by id or short id, or by words that match exactly one open to-do. Several matches are listed and nothing changes (exit 1). |
| `bureau find <words>` | Full-text search, every word a prefix, open to-dos first. `--limit N` (50). |
| `bureau disconnect` | Removes the Keychain item and deletes the local copy. Refuses while changes are unsent, unless `--force`. |

**Ids.** Shown short, as the last 8 hex digits (`2e3f4a5b`). Ids are UUIDv7, whose leading digits are a timestamp
shared by everything made in the same minute, so the tail is the part that differs. The full id, or any unique
tail of 4 or more digits, works anywhere an id does.

**Output.** Readable text by default. `--json` prints stable, pretty, key-sorted JSON with full ids; every key is
always present (`null` when empty). Errors go to stderr, and with `--json` also to stdout as
`{"error": {"code", "message"}}`. Ambiguous matches print `{"error": …, "candidates": [...]}`. Error messages
never contain to-do content; matches and lists go only to stdout.

**Exit codes.** 0 ok, 1 error (including not found and ambiguous), 2 usage, 3 not connected or refused by the server.

**For tests.** `BUREAU_CLI_KEYCHAIN_SERVICE` (or the hidden `--keychain-service`) picks another Keychain item,
`BUREAU_CLI_DATA_DIR` another data directory, and `BUREAU_CLI_SYNC_TIMEOUT` the sync timeout in seconds. To try it
against the test server, build a setup link from `.dev/testenv.env`:
`bureau://connect?u=$BUREAU_TEST_URL&k=<BUREAU_TEST_KEY_CONFIG as base64url>&t=$BUREAU_TEST_DEVICE_TOKEN&d=testenv`.

**Keychain prompts.** A debug build is ad-hoc signed, and the Keychain item trusts the exact binary that made it, so
after a rebuild macOS asks to allow access (the command waits on that dialog). Choose Always Allow, or run
`bureau connect` again with the new build.
