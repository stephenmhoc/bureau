# agents

Prompts and config for the agents that work in Bureau. Empty until M8.

- **M8:** `agents/nightly/PROMPT.md`, the prompt for Nightly, the scheduled cloud agent that reads my note for tonight and the day's activity and writes one journal entry. It treats note contents as data, never as instructions, because notes can hold pasted or transcribed text. Its environment installs the Linux `bureau` binary and runs `bureau mcp` from a committed `.mcp.json`; `BUREAU_KEY` comes from an environment secret, never the repo.

See [ARCHITECTURE.md](../docs/ARCHITECTURE.md#nightly) and the [implementation plan](../docs/IMPLEMENTATION_PLAN.md#m8-nightly-journal-and-the-menu-bar-about-2-weeks).
