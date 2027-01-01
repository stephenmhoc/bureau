# agents

Prompts and config for the agents that work in Bureau. Its skills for agents are in `Packages/BureauKit/Sources/BureauKit/Model/AgentSkillTexts.swift`.

## Nightly

`nightly/` is what the scheduled cloud agent needs. None of it is scheduled or connected by being here.

| File | What it's for |
|---|---|
| `PROMPT.md` | The scheduled task's prompt. It treats what's in notes and to-dos as data, since they can hold pasted or transcribed text. |
| `.mcp.json` | Runs `bureau mcp`. No key and no address: both come from the environment. |
| `.claude/settings.json` | Denies the agent a shell, files and the web, which it doesn't need. A list of what's denied, so look at it again when Claude Code gains tools. |
| `setup.sh` | The environment's setup script, which installs the Linux `bureau`. |

A prompt can't make an agent safe from what it reads. What holds whatever a note says is on the server: the key's permissions and lists, its daily limits, and that everything it does carries its name and can be undone. The denied tools keep it from sending what it reads elsewhere.

### Setting it up

1. **The key**, on the server. The name must be `nightly`: that's how the server knows whose entry to look for.

       BureauServer admin new-agent-key nightly --everything \
         --permissions read.todos,read.notes,read.journal,create.journal,update.journal.own,delete.journal.own,ask \
         --needs-you-a-day 3 --suggestions-a-day 0

   Instead of `--everything`, `--area <uuid>` and `--project <uuid>` (each as often as needed) with `--journal` keep it to some lists. It always needs the journal.
2. **The time zone**, once: `BureauServer admin time-zone Europe/London`, with yours. Until it's set, days and nights go by UTC.
3. **A repository** of its own, private, with `.mcp.json` and `.claude/settings.json` in its root. Claude Code reads both only when the task has exactly one repository, and only from its root, so this one won't do.
4. **A cloud environment** of its own:
   - Network access: Limited, with the server's host in Allowed domains. "Allow package managers" is only needed for `setup.sh`, which uses GitHub and Ubuntu's packages.
   - Setup script: `setup.sh`, with the version and checksum filled in.
   - Variables: `BUREAU_KEY` (the key), `BUREAU_SERVER` (`https://…`) and `BUREAU_SERVER_KEY` (the key config, base64, from `BureauServer key-config`).
5. **The scheduled task**: that repository and environment, `PROMPT.md` as the prompt, every connector removed, at an hour that leaves time before 7:00.

**The key is in an environment variable, not a network secret.** Claude Code's network secrets are added to a request's headers on its way out, and here the key travels inside the sealed request, where nothing on the way can add it. So whoever can use or edit that environment can read the key, and so could the agent if it had a shell. Use the environment for nothing else, give the key an expiry (`--expires-days`), and if in doubt run `BureauServer admin revoke-agent nightly`.

### Each night

- I leave a note with `bureau nightly "…"`. There's one a night, and from 7:00 it's for the coming night.
- The agent reads it, writes one journal entry, and flags at most three things.
- If there's no entry by 7:00 in my time zone, the server writes one itself saying so. It doesn't while the agent is paused, revoked or without a key that works; if that ends later in the day, it does then.

See [ARCHITECTURE.md](../docs/ARCHITECTURE.md#nightly).
